// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import FirebaseShared
import Foundation
import SortedCollections

/// Encodes values straight to nodes, as `FirebaseDataEncoder` and
/// `nodeFrom` together make them, without the Foundation values between.
///
/// It uses the encoder's date, data, non-conforming float and key
/// strategies, and its `userInfo`, and applies the rules of `nodeFrom`
/// (`.sv` server values, `.priority`, `.value`, nulls and empty containers
/// dropped). Unlike `nodeFrom`, invalid data (keys with `.#$[]/`, NaN,
/// infinities, strings over 10 MB) throws `EncodingError.invalidValue`
/// instead of stopping the program. `.blob` data can't be stored, so it
/// throws too.
struct FNodeEncoder: Sendable {
    let context: FNodeEncodingContext

    init(_ encoder: FirebaseDataEncoder) {
        context = FNodeEncodingContext(encoder)
    }

    func encode<T: Encodable>(_ value: T) throws -> FNode {
        let encoded = try context.box(value, at: .root)
        do {
            return try context.node(encoded, depth: 0)
        } catch {
            throw error.error
        }
    }
}

/// A value being encoded. Containers are references, so nested containers
/// and super encoders can fill them in after they're placed.
enum FEncodedValue {
    case null
    case leaf(LeafValue)
    case object(FEncodedObject)
    case array(FEncodedArray)
    /// What an encoder handed out for later (a super encoder) encodes.
    case pending(FEncodedSlot)
}

final class FEncodedObject {
    var children: [String: FEncodedValue]

    /// Room for 8 children unless told otherwise: growing one at a time
    /// took four allocations for 10.
    init(capacity: Int = 8) {
        children = .init(minimumCapacity: capacity)
    }
}

final class FEncodedArray {
    var elements: [FEncodedValue] = []

    init() {
        elements.reserveCapacity(4)
    }
}

/// Where an encoder puts its value: the encoder itself, so that encoding a
/// value takes one allocation, not two.
class FEncodedSlot {
    var value: FEncodedValue?
}

/// The encoder's options, shared by one encode. (Unchecked: it doesn't
/// change, as FNodeDecodingContext.)
final class FNodeEncodingContext: @unchecked Sendable {
    let dateStrategy: FirebaseDataEncoder.DateEncodingStrategy
    let dataStrategy: FirebaseDataEncoder.DataEncodingStrategy
    let floatStrategy: FirebaseDataEncoder.NonConformingFloatEncodingStrategy
    let keyStrategy: FirebaseDataEncoder.KeyEncodingStrategy
    let userInfo: [CodingUserInfoKey: Any]

    init(_ encoder: FirebaseDataEncoder) {
        dateStrategy = encoder.dateEncodingStrategy
        dataStrategy = encoder.dataEncodingStrategy
        floatStrategy = encoder.nonConformingFloatEncodingStrategy
        keyStrategy = encoder.keyEncodingStrategy
        userInfo = encoder.userInfo
    }

    // MARK: Values

    func box<T: Encodable>(_ value: T, at path: FCodingPath) throws -> FEncodedValue {
        switch value {
        case let date as Date:
            return try box(date, at: path)
        case let data as Data:
            return try box(data, at: path)
        case let url as URL:
            return .leaf(.string(url.absoluteString))
        case let decimal as Decimal:
            return .leaf(.number(NSDecimalNumber(decimal: decimal)))
        case let dictionary as FNodeStringKeyedEncodable:
            // As FirebaseDataEncoder does, without converting the keys.
            return try dictionary.box(context: self, at: path)
        default:
            let encoder = FNodeValueEncoder(context: self, path: path)
            try value.encode(to: encoder)
            // A value that encodes nothing is an empty object, as before.
            return encoder.value ?? .object(FEncodedObject())
        }
    }

    /// `path` is only built for values that can't be encoded.
    func float<T: BinaryFloatingPoint & LosslessStringConvertible>(_ value: T, at path: @autoclosure () -> FCodingPath)
        throws -> FEncodedValue {
        guard value.isFinite else {
            guard case .convertToString(let positiveInfinity, let negativeInfinity, let nan) = floatStrategy else {
                throw EncodingError.invalidValue(value, .init(
                    codingPath: path().keys,
                    debugDescription: "Unable to encode \(T.self).\(value) directly. Use "
                        + "NonConformingFloatEncodingStrategy.convertToString to specify how it should be encoded."
                ))
            }
            return .leaf(.string(value.isNaN ? nan : value < 0 ? negativeInfinity : positiveInfinity))
        }
        return .leaf(.double(Double(value)))
    }

    private func box(_ date: Date, at path: FCodingPath) throws -> FEncodedValue {
        switch dateStrategy {
        case .deferredToDate:
            return try encoded(at: path) { try date.encode(to: $0) }
        case .secondsSince1970:
            return .leaf(.double(date.timeIntervalSince1970))
        case .millisecondsSince1970:
            return .leaf(.double(1000 * date.timeIntervalSince1970))
        case .iso8601:
            let style = Date.ISO8601FormatStyle(dateSeparator: .dash, dateTimeSeparator: .standard,
                                                timeSeparator: .colon)
            return .leaf(.string(date.formatted(style)))
        case .formatted(let formatter):
            return .leaf(.string(formatter.string(from: date)))
        case .custom(let closure):
            return try encoded(at: path) { try closure(date, $0) }
        }
    }

    private func box(_ data: Data, at path: FCodingPath) throws -> FEncodedValue {
        switch dataStrategy {
        case .deferredToData:
            return try encoded(at: path) { try data.encode(to: $0) }
        case .base64:
            return .leaf(.string(data.base64EncodedString()))
        case .blob:
            throw EncodingError.invalidValue(data, .init(codingPath: path.keys,
                                                         debugDescription: "The Database can't store blobs."))
        case .custom(let closure):
            return try encoded(at: path) { try closure(data, $0) }
        }
    }

    private func encoded(at path: FCodingPath, _ encode: (any Encoder) throws -> Void) throws -> FEncodedValue {
        let encoder = FNodeValueEncoder(context: self, path: path)
        try encode(encoder)
        return encoder.value ?? .object(FEncodedObject())
    }

    func key(_ key: some CodingKey, at path: FCodingPath) -> String {
        switch keyStrategy {
        case .useDefaultKeys:
            key.stringValue
        case .convertToSnakeCase:
            FirebaseDataEncoder.KeyEncodingStrategy._convertToSnakeCase(key.stringValue)
        case .custom(let convert):
            convert(path.appending(key).keys).stringValue
        }
    }

    // MARK: Nodes

    /// An invalid value found while making the node. Its path is built as
    /// it's thrown up through the containers, so valid data builds none.
    struct NodeFailure: Error {
        let value: FEncodedValue
        let description: String
        /// The keys from the value up, innermost first.
        var keys: [any CodingKey] = []

        var error: EncodingError {
            .invalidValue(value, .init(codingPath: keys.reversed(), debugDescription: description))
        }
    }

    /// The node of an encoded value, by the rules of `nodeFrom`.
    func node(_ value: FEncodedValue, depth: Int) throws(NodeFailure) -> FNode {
        guard depth <= kFirebaseMaxObjectDepth else {
            throw NodeFailure(value: value, description: "Max object depth exceeded.")
        }
        switch value {
        case .null:
            return .empty
        case .leaf(let leaf):
            try validate(leaf)
            return .leaf(leaf)
        case .pending(let slot):
            return try node(slot.value ?? .null, depth: depth)
        case .array(let array):
            var children: [FChild] = []
            children.reserveCapacity(array.elements.count)
            for (index, element) in array.elements.enumerated() {
                let child = try node(element, depth: depth + 1, at: FCodingKey(index: index))
                if !child.isEmpty {
                    children.append(FChild(key: KeyIndex(key: String(index)), value: child))
                }
            }
            return children.isEmpty ? .empty : .children(FChildren(sortedChildren: children))
        case .object(let object):
            return try node(object, depth: depth)
        }
    }

    /// The node of a container's value, adding `key` to the path of a failure.
    private func node(_ value: FEncodedValue, depth: Int, at key: @autoclosure () -> any CodingKey)
        throws(NodeFailure) -> FNode {
        do {
            return try node(value, depth: depth)
        } catch {
            var failure = error
            failure.keys.append(key())
            throw failure
        }
    }

    private func node(_ object: FEncodedObject, depth: Int) throws(NodeFailure) -> FNode {
        if let serverValue = object.children[kServerValueSubKey] {
            guard object.children.count == 1 else {
                throw NodeFailure(value: .object(object), description: "Cannot store other keys with server value keys.")
            }
            return .leaf(.deferredValue(try serverValueOp(serverValue)))
        }
        var priority: FNode?
        if let value = object.children[kPayloadPriority] {
            let node = try node(value, depth: depth + 1, at: FCodingKey(kPayloadPriority))
            switch node.type {
            case .empty: break
            case .leaf(.string), .leaf(.int64), .leaf(.double): priority = node
            default: throw NodeFailure(value: value, description: "Invalid priority: must be a string or a number.")
            }
        }
        if let value = object.children[kPayloadValue] {
            let node = try node(value, depth: depth + 1, at: FCodingKey(kPayloadValue))
            guard case .leaf(let leaf) = node.type else {
                throw NodeFailure(value: value,
                                  description: "Invalid data type used with .value: can only be a string, number or boolean.")
            }
            return .leaf(leaf, priority: priority)
        }
        var children: [FChild] = []
        children.reserveCapacity(object.children.count)
        for (key, value) in object.children where key != kPayloadPriority {
            guard FValidation.isValidKey(key) else {
                throw NodeFailure(
                    value: value,
                    description: "Invalid key \"\(key)\": keys must be non-empty and can't contain '/' '.' '#' '$' '[' or ']'.",
                    keys: [FCodingKey(key)]
                )
            }
            let child = try node(value, depth: depth + 1, at: FCodingKey(key))
            if !child.isEmpty {
                children.append(FChild(key: KeyIndex(key: key), value: child))
            }
        }
        guard !children.isEmpty else { return .empty }
        children.sort { $0.key < $1.key }
        return .children(FChildren(sortedChildren: children), priority: priority)
    }

    private func serverValueOp(_ value: FEncodedValue) throws(NodeFailure) -> ServerValueOp {
        switch value {
        case .leaf(.string(ServerValues.timestampKey)):
            return .timestamp
        case .object(let object):
            if object.children.count == 1, case .leaf(let delta) = object.children[ServerValues.incrementKey],
               delta.doubleValue != nil {
                return .increment(delta)
            }
        default:
            break
        }
        throw NodeFailure(value: value, description: "Unexpected server value.")
    }

    private func validate(_ leaf: LeafValue) throws(NodeFailure) {
        switch leaf {
        case .double(let double) where !double.isFinite:
            throw NodeFailure(value: .leaf(leaf), description: "Cannot store \(double).")
        case .string(let string) where string.utf8.count > kFirebaseMaxLeafSize:
            throw NodeFailure(value: .leaf(leaf),
                              description: "String exceeds max size of \(kFirebaseMaxLeafSize) utf8 bytes.")
        default:
            break
        }
    }
}

// MARK: - Encoder

/// An `Encoder` for one value, which ends up in `value`.
private final class FNodeValueEncoder: FEncodedSlot, Encoder, SingleValueEncodingContainer {
    let context: FNodeEncodingContext
    let path: FCodingPath

    init(context: FNodeEncodingContext, path: FCodingPath) {
        self.context = context
        self.path = path
    }

    var codingPath: [any CodingKey] { path.keys }
    var userInfo: [CodingUserInfoKey: Any] { context.userInfo }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        // Asking again gives the same container.
        let object: FEncodedObject
        if case .object(let existing) = value {
            object = existing
        } else {
            object = FEncodedObject()
            value = .object(object)
        }
        return KeyedEncodingContainer(FNodeKeyedEncodingContainer<Key>(object: object, context: context, path: path))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        let array: FEncodedArray
        if case .array(let existing) = value {
            array = existing
        } else {
            array = FEncodedArray()
            value = .array(array)
        }
        return FNodeUnkeyedEncodingContainer(array: array, context: context, path: path)
    }

    func singleValueContainer() -> any SingleValueEncodingContainer {
        self
    }

    func encodeNil() { self.value = .null }
    func encode(_ value: Bool) { self.value = .leaf(.bool(value)) }
    func encode(_ value: String) { self.value = .leaf(.string(value)) }
    func encode(_ value: Double) throws { self.value = try context.float(value, at: path) }
    func encode(_ value: Float) throws { self.value = try context.float(value, at: path) }
    func encode(_ value: Int) { self.value = .leaf(.int(value)) }
    func encode(_ value: Int8) { self.value = .leaf(.int(value)) }
    func encode(_ value: Int16) { self.value = .leaf(.int(value)) }
    func encode(_ value: Int32) { self.value = .leaf(.int(value)) }
    func encode(_ value: Int64) { self.value = .leaf(.int(value)) }
    func encode(_ value: UInt) { self.value = .leaf(.int(value)) }
    func encode(_ value: UInt8) { self.value = .leaf(.int(value)) }
    func encode(_ value: UInt16) { self.value = .leaf(.int(value)) }
    func encode(_ value: UInt32) { self.value = .leaf(.int(value)) }
    func encode(_ value: UInt64) { self.value = .leaf(.int(value)) }
    func encode<T: Encodable>(_ value: T) throws { self.value = try context.box(value, at: path) }
}

extension LeafValue {
    /// An integer as `.int64`, or `.double` if it doesn't fit (as `number(_:)`).
    static func int(_ value: some BinaryInteger) -> LeafValue {
        Int64(exactly: value).map(LeafValue.int64) ?? .double(Double(value))
    }
}

private struct FNodeKeyedEncodingContainer<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let object: FEncodedObject
    let context: FNodeEncodingContext
    let path: FCodingPath

    var codingPath: [any CodingKey] { path.keys }

    private func set(_ value: FEncodedValue, _ key: Key) {
        object.children[context.key(key, at: path)] = value
    }

    mutating func encodeNil(forKey key: Key) { set(.null, key) }
    mutating func encode(_ value: Bool, forKey key: Key) { set(.leaf(.bool(value)), key) }
    mutating func encode(_ value: String, forKey key: Key) { set(.leaf(.string(value)), key) }
    mutating func encode(_ value: Double, forKey key: Key) throws { set(try context.float(value, at: path.appending(key)), key) }
    mutating func encode(_ value: Float, forKey key: Key) throws { set(try context.float(value, at: path.appending(key)), key) }
    mutating func encode(_ value: Int, forKey key: Key) { set(.leaf(.int(value)), key) }
    mutating func encode(_ value: Int8, forKey key: Key) { set(.leaf(.int(value)), key) }
    mutating func encode(_ value: Int16, forKey key: Key) { set(.leaf(.int(value)), key) }
    mutating func encode(_ value: Int32, forKey key: Key) { set(.leaf(.int(value)), key) }
    mutating func encode(_ value: Int64, forKey key: Key) { set(.leaf(.int(value)), key) }
    mutating func encode(_ value: UInt, forKey key: Key) { set(.leaf(.int(value)), key) }
    mutating func encode(_ value: UInt8, forKey key: Key) { set(.leaf(.int(value)), key) }
    mutating func encode(_ value: UInt16, forKey key: Key) { set(.leaf(.int(value)), key) }
    mutating func encode(_ value: UInt32, forKey key: Key) { set(.leaf(.int(value)), key) }
    mutating func encode(_ value: UInt64, forKey key: Key) { set(.leaf(.int(value)), key) }

    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        set(try context.box(value, at: path.appending(key)), key)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type,
                                                        forKey key: Key) -> KeyedEncodingContainer<NestedKey> {
        let nested = FEncodedObject()
        set(.object(nested), key)
        return KeyedEncodingContainer(FNodeKeyedEncodingContainer<NestedKey>(object: nested, context: context,
                                                                            path: path.appending(key)))
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
        let nested = FEncodedArray()
        set(.array(nested), key)
        return FNodeUnkeyedEncodingContainer(array: nested, context: context, path: path.appending(key))
    }

    mutating func superEncoder() -> any Encoder {
        superEncoder(at: FCodingKey.super.stringValue, codingKey: FCodingKey.super)
    }

    mutating func superEncoder(forKey key: Key) -> any Encoder {
        superEncoder(at: context.key(key, at: path), codingKey: key)
    }

    private func superEncoder(at key: String, codingKey: some CodingKey) -> any Encoder {
        let encoder = FNodeValueEncoder(context: context, path: path.appending(codingKey))
        object.children[key] = .pending(encoder)
        return encoder
    }
}

private struct FNodeUnkeyedEncodingContainer: UnkeyedEncodingContainer {
    let array: FEncodedArray
    let context: FNodeEncodingContext
    let path: FCodingPath

    var codingPath: [any CodingKey] { path.keys }
    var count: Int { array.elements.count }

    private var nextPath: FCodingPath { path.appending(FCodingKey(index: count)) }

    private func append(_ value: FEncodedValue) {
        array.elements.append(value)
    }

    mutating func encodeNil() { append(.null) }
    mutating func encode(_ value: Bool) { append(.leaf(.bool(value))) }
    mutating func encode(_ value: String) { append(.leaf(.string(value))) }
    mutating func encode(_ value: Double) throws { append(try context.float(value, at: nextPath)) }
    mutating func encode(_ value: Float) throws { append(try context.float(value, at: nextPath)) }
    mutating func encode(_ value: Int) { append(.leaf(.int(value))) }
    mutating func encode(_ value: Int8) { append(.leaf(.int(value))) }
    mutating func encode(_ value: Int16) { append(.leaf(.int(value))) }
    mutating func encode(_ value: Int32) { append(.leaf(.int(value))) }
    mutating func encode(_ value: Int64) { append(.leaf(.int(value))) }
    mutating func encode(_ value: UInt) { append(.leaf(.int(value))) }
    mutating func encode(_ value: UInt8) { append(.leaf(.int(value))) }
    mutating func encode(_ value: UInt16) { append(.leaf(.int(value))) }
    mutating func encode(_ value: UInt32) { append(.leaf(.int(value))) }
    mutating func encode(_ value: UInt64) { append(.leaf(.int(value))) }

    mutating func encode<T: Encodable>(_ value: T) throws {
        append(try context.box(value, at: nextPath))
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type)
        -> KeyedEncodingContainer<NestedKey> {
        let nested = FEncodedObject()
        let path = nextPath
        append(.object(nested))
        return KeyedEncodingContainer(FNodeKeyedEncodingContainer<NestedKey>(object: nested, context: context,
                                                                            path: path))
    }

    mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
        let nested = FEncodedArray()
        let path = nextPath
        append(.array(nested))
        return FNodeUnkeyedEncodingContainer(array: nested, context: context, path: path)
    }

    mutating func superEncoder() -> any Encoder {
        let encoder = FNodeValueEncoder(context: context, path: nextPath)
        append(.pending(encoder))
        return encoder
    }
}

// MARK: - Dictionaries

/// `[String: Value]`, which encodes its keys unconverted.
private protocol FNodeStringKeyedEncodable {
    func box(context: FNodeEncodingContext, at path: FCodingPath) throws -> FEncodedValue
}

extension Dictionary: FNodeStringKeyedEncodable where Key == String, Value: Encodable {
    fileprivate func box(context: FNodeEncodingContext, at path: FCodingPath) throws -> FEncodedValue {
        let object = FEncodedObject(capacity: count)
        for (key, value) in self {
            object.children[key] = try context.box(value, at: path.appending(FCodingKey(key)))
        }
        return .object(object)
    }
}
