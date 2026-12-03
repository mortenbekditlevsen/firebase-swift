// Copyright 2017 Google LLC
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

import SortedCollections
import Foundation

public enum FSnapshotUtilities {
    enum FDataHashVersion {
        case v1
        case v2
    }

    static func nodeFrom(_ val: Any?) -> FNode {
        nodeFrom(val, priority: nil)
    }

    static func nodeFrom(_ val: Any?, priority: Any?) -> FNode {
        nodeFrom(val, priority: priority, withValidationFrom: "nodeFrom:priority:")
    }

    static func nodeFrom(_ val: Any?, withValidationFrom fn: String) -> FNode {
        var path: [String] = []
        return nodeFrom(val, priority: nil, withValidationFrom: fn, atDepth: 0, path: &path)
    }

    static func nodeFrom(_ val: Any?, priority: Any?, withValidationFrom fn: String) -> FNode {
        var path: [String] = []
        return nodeFrom(val, priority: priority, withValidationFrom: fn, atDepth: 0, path: &path)
    }

    static func nodeFrom(_ val: Any?, priority: Any?, withValidationFrom fn: String, atDepth depth: Int, path: inout [String]) -> FNode {
        internalNodeFrom(val, priority: priority, withValidationFrom: fn, atDepth: depth, path: &path)
    }

    static func compoundWriteFromDictionary(_ values: [String: Any], withValidationFrom fn: String) -> FCompoundWrite {
        var compoundWrite = FCompoundWrite.emptyWrite
        var updatePaths: [FPath] = []
        for (keyId, value) in values {
            let key = FValidation.validateFrom(fn, validUpdateDictionaryKey: keyId, withValue: value)
            let path = FPath(with: key)
            let node = FSnapshotUtilities.nodeFrom(value, withValidationFrom: fn)
            updatePaths.append(path)
            compoundWrite = compoundWrite.addWrite(node, atPath: path)
        }
        // Check that the update paths are not descendants of each other.
        updatePaths.sort { a, b in
            a.compare(b) == .orderedAscending
        }
        var prevPath: FPath? = nil
        for path in updatePaths {
            if let prev = prevPath, prev.contains(path) {
                fatalError("(\(fn)) Invalid path in object. Path (\(prev)) is an ancestor of (\(path)).")
            }
            prevPath = path
        }
        return compoundWrite
    }

     static func internalNodeFrom(_ val: Any?, priority: Any?, withValidationFrom fn: String, atDepth depth: Int, path: inout [String]) -> FNode {
         guard depth <= kFirebaseMaxObjectDepth else {
             let pathString = path[0..<100].joined(separator: ".")
             fatalError("(\(fn)) Max object depth exceeded: \(pathString)...")
         }
         guard let val else {
             return .empty
         }

         if priority == nil, let leaf = swiftLeaf(val, withValidationFrom: fn, path: path) {
             return FNode.leaf(leaf, priority: .empty)
         }
         if isNull(val) {
             return .empty
         }
         var value: Any = val
         if let priority {
             FValidation.validateFrom(fn, isValidPriorityValue: priority, withPath: path)
         }
         var priority = FSnapshotUtilities.nodeFrom(priority)
         var isLeafNode = false
         if let dict = val as? [String: Any] {
             if let rawPriority = dict[kPayloadPriority] {
                 FValidation.validateFrom(fn, isValidPriorityValue: rawPriority, withPath: path)
                 priority = nodeFrom(rawPriority)
             }
             if let payload = dict[kPayloadValue] {
                 value = payload
                 if FValidation.validateFrom(fn, isValidLeafValue: value, withPath: path) {
                     isLeafNode = true
                 } else {
                     fatalError("(\(fn)) Invalid data type used with .value. Can only use NSString and NSNumber or be null. Found \(type(of: value)) instead.")
                 }
             }
         }
         if !isLeafNode && FValidation.validateFrom(fn, isValidLeafValue: value, withPath: path) {
             isLeafNode = true
         }

         if isLeafNode {
             let leafValue: LeafValue
             if !isSwiftCollection(value), isBoolean(value), let boolVal = value as? Bool {
                 // Check Bool before NSNumber since Bool bridges to NSNumber
                 leafValue = .bool(boolVal)
             } else if !isSwiftCollection(value), let numVal = value as? NSNumber {
                 leafValue = .number(numVal)
             } else if let strVal = value as? String {
                 leafValue = .string(strVal)
             } else if let dict = value as? [String: Any], let svValue = dict[kServerValueSubKey] {
                 // Deferred server value placeholder
                 let op: ServerValueOp
                 if let scalar = svValue as? String, scalar == ServerValues.timestampKey {
                     op = .timestamp
                 } else if let complex = svValue as? [String: Any],
                           let delta = complex[ServerValues.incrementKey] as? NSNumber {
                     op = .increment(.number(delta))
                 } else {
                     fatalError("(\(fn)) Unexpected server value type: \(type(of: svValue))")
                 }
                 leafValue = .deferredValue(op)
             } else {
                 fatalError("(\(fn)) Unexpected leaf value type: \(type(of: value))")
             }
             return FNode.leaf(leafValue, priority: priority)
         }

         // Unlike with JS, we have to handle the dictionary and array cases
         // separately.

         if let dval = value as? [String: Any] {
             var children: [String: FNode] = .init(minimumCapacity: dval.count)

             // Avoid creating a million newPaths by appending to old one
             for (keyId, child) in dval {
                 let key = FValidation.validateFrom(fn, validDictionaryKey: keyId, withPath: path)
                 if !key.hasPrefix(kPayloadMetadataPrefix) {
                     path.append(key)
                     let childNode = nodeFrom(child, priority: nil, withValidationFrom: fn, atDepth: depth + 1, path: &path)
                     path.removeLast()
                     if !childNode.isEmpty {
                         children[key] = childNode
                     }
                 }
             }
             if children.isEmpty {
                 return .empty
             } else {
                 let dict = FChildren(keysWithValues: children.map { (KeyIndex(key: $0.key), $0.value) })
                 return .children(dict, priority: priority)
             }
         } else if let aval = value as? [Any] {
             var children: [String: FNode] = .init(minimumCapacity: aval.count)

             for i in 0..<aval.count {
                 let key = "\(i)"
                 path.append(key)
                 let childNode = nodeFrom(aval[i], priority: nil, withValidationFrom: fn, atDepth: depth + 1, path: &path)
                 path.removeLast()

                 if !childNode.isEmpty {
                     children[key] = childNode
                 }
             }

             if children.isEmpty {
                 return .empty
             } else {
                 let dict = FChildren(keysWithValues: children.map { (KeyIndex(key: $0.key), $0.value) })

                 return .children(dict, priority: priority)
             }
         } else {
             let pathString = path.prefix(50).joined(separator: ".")
             fatalError("(\(fn)) Cannot store object of type \(type(of: value)) at \(pathString). Can only store objects of type NSNumber, NSString, NSDictionary, and NSArray.")
         }
     }

    /// The leaf for a value of the Swift types writes usually hold, found by
    /// its exact type, or nil for any other value. The general path casts the
    /// value to `NSNumber` and other bridged types, and looking up the
    /// conformances for those casts took most of the time of a write.
    private static func swiftLeaf(_ value: Any, withValidationFrom fn: String,
                                  path: [String]) -> LeafValue? {
        let valueType = type(of: value)
        if valueType == String.self {
            let string = value as! String
            _ = FValidation.validateFrom(fn, isValidLeafValue: string, withPath: path)
            return .string(string)
        } else if valueType == Int.self {
            return .int64(Int64(value as! Int))
        } else if valueType == Double.self {
            let double = value as! Double
            if double.isNaN {
                let pathString = path.prefix(50).joined(separator: ".")
                fatalError("(\(fn)) Cannot store NaN at path: \(pathString).")
            }
            return .double(double)
        } else if valueType == Bool.self {
            return .bool(value as! Bool)
        } else if valueType == Int64.self {
            return .int64(value as! Int64)
        }
        return nil
    }

    static func validatePriorityNode(_ priorityNode: FNode) {
        if case let .leaf(leafValue) = priorityNode.type {
            switch leafValue {
            case .string, .int64, .double:
                break // valid priority types
            case .bool:
                assertionFailure("Priority of unexpected type (bool).")
            case .deferredValue:
                break // deferred values are allowed as priority
            }
        } else {
            assert (priorityNode == .max || priorityNode.isEmpty, "Priority of unexpected type.")
        }
        // Don't call getPriority() on MAX_NODE to avoid hitting assertion.
        assert (priorityNode == .max || priorityNode.getPriority().isEmpty, "Priority nodes can't have a priority of their own.")
    }

    static func estimateSerializedNodeSize(_ node: FNode) -> Int {
        switch node.type {
        case .empty:
            return 4 // null keyword
        case let .leaf(value):
            return estimateLeafNodeSize(value, priority: node.getPriority())
        case let .children(children):
            if let cached = node.cachedSizeEstimate {
                return cached
            }
            var sum = 1 // opening brackets
            for (key, child) in children {
                // In UTF-8 bytes: counting characters breaks graphemes, and
                // this is an estimate (upstream counts UTF-16 units).
                sum += key.key.utf8.count
                sum += 4 // quotes around key and colon and (comma or closing bracket)
                sum += estimateSerializedNodeSize(child)
            }
            node.cacheSizeEstimate(sum)
            return sum
        }
    }

    static func estimateLeafNodeSize(_ value: LeafValue, priority: FNode) -> Int {
        // These values are somewhat arbitrary, but we don't need an exact value so
        // prefer performance over exact value
        let valueSize: Int
        switch value {
        case .int64, .double:
            valueSize = 8 // estimate each number with 8 bytes
        case .bool:
            valueSize = 4 // true or false need roughly 4 bytes
        case .string(let s):
            valueSize = 2 + s.utf8.count // add 2 for quotes
        case .deferredValue:
            valueSize = 8 // rough estimate for deferred values
        }
        if priority.isEmpty {
            return valueSize
        } else if case let .leaf(priorityValue) = priority.type {
            // Account for extra overhead due to the extra JSON object and the
            // ".value" and ".priority" keys, colons, comma
            let leafPriorityOverhead = 2 + 8 + 11 + 2 + 1;
            return leafPriorityOverhead + valueSize +
            estimateLeafNodeSize(priorityValue, priority: .empty)
        } else {
            return valueSize
        }
    }


    static func appendHashRepresentation(for leafNode: FNode, to output: inout String, hashVersion: FDataHashVersion) {
        guard case let .leaf(leafValue) = leafNode.type else {
            return
        }
        if !leafNode.getPriority().isEmpty {
            output += "priority:"
            appendHashRepresentation(for: leafNode.getPriority(),
                                        to: &output,
                                        hashVersion: hashVersion)
            output += ":"
        }
        switch leafValue {
        case .bool(let v):
            output += "boolean:"
            output += v ? "true" : "false"
        case .int64, .double:
            // As doubles, as the server (and upstream, and Android) hash numbers.
            output += "number:"
            output += FUtilities.ieee754String(for: leafValue.doubleValue!)
        case .string(let v):
            output += "string:"
            switch hashVersion {
            case .v1:
                output += v
            case .v2:
                appendHashV2Representation(for: v, to: &output)
            }
        case .deferredValue:
            fatalError("Deferred values should be resolved before hashing")
        }
    }


    static func appendHashV2Representation(for string: String, to output: inout String) {
        output += "\""
        if string.utf8.contains(where: { $0 == UInt8(ascii: "\\") || $0 == UInt8(ascii: "\"") }) {
            output += string
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
        } else {
            output += string
        }
        output += "\""
    }

}

/// A Swift array or dictionary. Casting one to a Foundation class (`as?
/// NSNumber`, `as? NSNull`) can't succeed, but tries the bridge first, which
/// on swift-corelibs-foundation copies the whole collection into Foundation
/// objects (on Darwin, the bridge is lazy): that was a quarter of the CPU time
/// of S4b's writes on Linux. Checking for this protocol never bridges.
private protocol FSwiftCollection {}
extension Array: FSwiftCollection {}
extension Dictionary: FSwiftCollection {}

func isSwiftCollection(_ value: Any) -> Bool {
    value is any FSwiftCollection
}

/// Whether `value` is `NSNull`, without bridging a Swift collection to find
/// out.
func isNull(_ value: Any) -> Bool {
    !isSwiftCollection(value) && (value as? NSNull) === NSNull()
}

/// Whether `value` is a Boolean rather than a number. `as? Bool` alone isn't
/// enough: on Darwin it also matches `NSNumber` 0 and 1, which is what JSON
/// numbers from the server decode to.
func isBoolean(_ value: Any) -> Bool {
    #if canImport(Darwin)
    if let number = value as? NSNumber {
        return number === kCFBooleanTrue || number === kCFBooleanFalse
    }
    #else
    if type(of: value) == Bool.self { return true }
    // swift-corelibs-foundation's JSONSerialization decodes booleans as
    // instances of the class `NSNumber(value: true)` has, numbers as plain
    // `NSNumber`s.
    if value is NSNumber {
        return type(of: value as AnyObject) == type(of: NSNumber(value: true))
    }
    #endif
    return type(of: value) == Bool.self
}
