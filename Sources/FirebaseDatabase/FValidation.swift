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

import Foundation

/*
class FValidationOld {
    static func validatePriorityValue(_ value: Any) -> Bool {
        FValidation.validatePriorityValue(value)
    }
    static func validateFrom(_ fn: String, validRootPathString pathString: String) {
        FValidation.validateFrom(fn, validRootPathString: pathString)
    }
    static func validateFrom(_ fn: String, validURL parsedUrl: FParsedUrl) {
        FValidation.validateFrom(fn, validURL: parsedUrl)
    }

    static func validateFrom(_ fn: String, validKey key: String) {
        FValidation.validateFrom(fn, validKey: key)
    }

    static func validateFrom(_ fn: String, validPathString pathString: String) {
        FValidation.validateFrom(fn, validPathString: pathString)
    }
    static func validateFrom(_ fn: String, writablePath path: FPath) {
        FValidation.validateFrom(fn, writablePath: path)
    }
    static func validateFrom(_ fn: String, knownEventType event: DataEventType) {
        FValidation.validateFrom(fn, knownEventType: event)
    }
}
 */

public enum FValidation {

    // NOTE: This error can only happen when bridging from Objective-C.
    // In Swift we can't construct the invalid case.
    static func validateFrom(_ fn: String, knownEventType event: DataEventType) {
        switch event {
        case .value, .childAdded, .childChanged, .childMoved, .childRemoved:
            ()
//        default:
//            fatalError("(\(fn)) Unknown event type: \(event.rawValue)")
        }
    }

    static func validateFrom(_ fn: String, writablePath path: FPath) {
        guard path.getFront() != kDotInfoPrefix else {
            fatalError("(\(fn)) failed write to path \(path.description): Can't modify data under: \(kDotInfoPrefix).")
        }
    }

    // MARK: Snapshot validation
    static func validateFrom(_ fn: String, isValidPriorityValue value: Any, withPath path: [String]) {
        _ = validateFrom(fn, isValidPriorityValue: value, withPath: path, throwError: true)
    }

    /**
     * Returns YES if priority is valid.
     */
    static func validatePriorityValue(_ value: Any) -> Bool {
        validateFrom("", isValidPriorityValue: value, withPath: [], throwError: false)
    }

    /**
     * Helper for validating priorities.  If passed true for throwError, it'll throw
     * descriptive errors on validation problems.  Else, it'll just return true/false.
     */
    static func validateFrom(_ fn: String,
        isValidPriorityValue value: Any,
                    withPath path: [String],
                  throwError: Bool) -> Bool {
        let handleError: (String) -> Bool = { type in
            if throwError {
                let pathString = path.prefix(50).joined(separator: ".")
                fatalError("(\(fn)) Cannot store \(type) as priority at path: \(pathString).")
            } else {
                return false
            }
        }

        if let numberValue = value as? NSNumber {
            guard !NSDecimalNumber.notANumber.isEqual(to: numberValue) else {
                return handleError("NaN")
            }
            // XXX TODO: Doesn't work without objc support. Anything else we may do?
//            if numberValue === kCFBooleanTrue || numberValue === kCFBooleanFalse {
//                return handleError("true/false")
//            }
        } else if let dval = value as? [String: Any] {
            if dval[kServerValueSubKey] != nil {
                if dval.count > 1 {
                    return handleError("other keys with server value keys")
                }
            } else {
                return handleError("an NSDictionary")
            }
        } else if value is NSArray {
            return handleError("an NSArray")
        }
        // It's valid!
        return true
    }

    static func validateFrom(_ fn: String, isValidLeafValue value: Any?, withPath path: [String]) -> Bool {
        let handleError: (String) -> Never = { message in
            let pathString = path.prefix(50).joined(separator: ".")
            fatalError("(\(fn)) \(message) \(pathString).")
        }

        if let theString = value as? String {
            // Try to avoid conversion to bytes if possible
            if theString.maximumLengthOfBytes(using: .utf8) > kFirebaseMaxLeafSize &&
                theString.lengthOfBytes(using: .utf8) > kFirebaseMaxLeafSize {
                handleError("String exceeds max size of \(kFirebaseMaxLeafSize) utf8 bytes:")
            }
            return true
        } else if !isSwiftCollection(value), let numberVal = value as? NSNumber {
            // Cannot store NaN, but otherwise can store NSNumbers.
            guard !NSDecimalNumber.notANumber.isEqual(to: numberVal) else {
                handleError("Cannot store NaN at path:")
            }
            return true
        } else if let dval = value as? [String: Any] {
            if dval[kServerValueSubKey] != nil {
                guard dval.count <= 1 else {
                    handleError("Cannot store other keys with server value keys. ")
                }
                return true
            }
            return false
        } else if value == nil || isNull(value!) {
            // Null is valid type to store at leaf
            return true
        }
        return false
    }

    static func parseAndValidateKey(_ keyId: Any, fromFunction fn: String, path: [String]) -> String {
        guard let keyId = keyId as? String else {
            let pathString = path.prefix(50).joined(separator: ".")
            fatalError("(\(fn)) Non-string keys are not allowed in object at path: \(pathString)")
        }
        return keyId
    }

    static func validateFrom(_ fn: String, validDictionaryKey keyId: Any, withPath path: [String]) -> String {
        let key = parseAndValidateKey(keyId, fromFunction: fn, path: path)
        if key != kPayloadPriority &&
            key != kPayloadValue &&
            key != kServerValueSubKey &&
            !isValidKey(key) {
                let pathString = path.prefix(50).joined(separator: ".")
                fatalError("(\(fn)) Invalid key in object at path: \(pathString). Keys must be non-empty and cannot contain '/' '.' '#' '$' '[' or ']'")
            }
        return key
    }
    
    static func validateFrom(_ fn: String, validUpdateDictionaryKey keyId: Any, withValue value: Any) -> String {
        let pathKey = parseAndValidateKey(keyId, fromFunction: fn, path: [])
        let path = FPath(with: pathKey)
        var keyNum = 0
        for key in path.components {
            if key == kPayloadPriority && keyNum == path.length() - 1 {
                validateFrom(fn, isValidPriorityValue: value, withPath: [])
            } else {
                keyNum += 1
                if !isValidKey(key) {
                    fatalError("(\(fn)) Invalid key in object. Keys must be non-empty and cannot contain '.' '#' '$' '[' or ']'")
                }
            }
        }
        return pathKey
    }

    static func validateFrom(_ fn: String, validKey key: String) {
        guard isValidKey(key) else {
            fatalError("(\(fn)) Must be a non-empty string and not contain '/' '.' '#' '$' '[' or ']'")
        }
    }

    /// By their UTF-8, which only has these ASCII bytes where the string has
    /// these characters: `rangeOfCharacter(from:)` with a `CharacterSet` is
    /// slow on swift-corelibs-foundation, and every key of every write is
    /// checked.
    static func isValidPathString(_ pathString: String) -> Bool {
        !pathString.isEmpty && !pathString.utf8.contains {
            $0 == UInt8(ascii: "[") || $0 == UInt8(ascii: "]") || $0 == UInt8(ascii: ".")
                || $0 == UInt8(ascii: "#") || $0 == UInt8(ascii: "$")
        }
    }

    static func validateFrom(_ fn: String, validPathString pathString: String) {
        guard isValidPathString(pathString) else {
            fatalError("(\(fn)) Must be a non-empty string and not contain '.' '#' '$' '[' or ']'")
        }
    }

    static let dotInfoRegex: NSRegularExpression = try! NSRegularExpression(pattern: "^\\/*\\.info(\\/|$)", options: [])
    static func validateFrom(_ fn: String, validRootPathString pathString: String) {
        var tempPath = pathString
        // HACK: Obj-C regex are kinda' slow.  Do a plain string search first before
        // bothering with the regex.
        if (tempPath.contains(kDotInfoPrefix)) {
            tempPath = dotInfoRegex.stringByReplacingMatches(in: tempPath, options: [], range: NSRange(location: 0, length: tempPath.utf16.count), withTemplate: "/")
        }
        validateFrom(fn, validPathString: tempPath)
    }

    static func validateFrom(_ fn: String, validURL parsedUrl: FParsedUrl) {
        let pathString = parsedUrl.path.description
        self.validateFrom(fn, validRootPathString: pathString)
    }

    /// As `isValidPathString`, and without "/".
    static func isValidKey(_ key: String) -> Bool {
        !key.isEmpty && !key.utf8.contains {
            $0 == UInt8(ascii: "[") || $0 == UInt8(ascii: "]") || $0 == UInt8(ascii: ".")
                || $0 == UInt8(ascii: "#") || $0 == UInt8(ascii: "$") || $0 == UInt8(ascii: "/")
        }
    }
}
