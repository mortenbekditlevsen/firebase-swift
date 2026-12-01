/*
 * Copyright 2019 Google
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

@_exported import struct FirebaseCore.Timestamp

import FirebaseShared
import Foundation
import Synchronization

#if SWIFT_PACKAGE
  @_exported import FirebaseFirestoreInternalWrapper
#else
  @_exported import FirebaseFirestoreInternal
#endif // SWIFT_PACKAGE

struct FirestorePassthroughTypes: StructureCodingPassthroughTypeResolver {
  /// Remembered for each type but Optionals (whose casts see the wrapped
  /// value): the encoders ask for every value they box, each element of an
  /// array too, and the answer is 13 dynamic casts.
  static func isPassthroughType<T>(_ t: T) -> Bool {
    let type = Swift.type(of: t as Any)
    guard !(type is any ExpressibleByNilLiteral.Type) else { return checked(t) }
    let id = ObjectIdentifier(type)
    if let known = known.withLock({ $0[id] }) {
      return known
    }
    let result = checked(t)
    known.withLock { $0[id] = result }
    return result
  }

  private static let known = Mutex<[ObjectIdentifier: Bool]>([:])

  private static func checked<T>(_ t: T) -> Bool {
    return
      t is GeoPoint ||
      t is Timestamp ||
      t is FieldValue ||
      t is DocumentReference ||
      t is VectorValue ||
      t is MinKey ||
      t is MaxKey ||
      t is RegexValue ||
      t is Int32Value ||
      t is Decimal128Value ||
      t is BSONObjectId ||
      t is BSONTimestamp ||
      t is Blob
  }
}
