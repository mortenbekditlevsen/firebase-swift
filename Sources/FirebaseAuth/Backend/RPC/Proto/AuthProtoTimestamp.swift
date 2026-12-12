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

import Foundation

/// The timestamps in backend responses, such as an enrollment's `enrolledAt` and a TOTP
/// enrollment's `finalizeEnrollmentTime` (upstream 13.3.0, #17036 and #17039).
///
/// The backend sends RFC 3339 strings, such as `2026-11-09T14:40:00.123Z`, and the fractional
/// seconds are optional. The POSIX locale also selects the Gregorian calendar, so the date
/// doesn't depend on the device's settings.
enum AuthProtoTimestamp {
  /// With fractional seconds. It keeps milliseconds and ignores further digits. Also the format
  /// `enrolledAt` is saved in, with the user.
  nonisolated(unsafe) private static let withFractionalSeconds: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
    return formatter
  }()

  /// Without fractional seconds, which RFC 3339 allows.
  nonisolated(unsafe) private static let withoutFractionalSeconds: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
    return formatter
  }()

  /// The date of `timestamp`, or nil if it isn't an RFC 3339 timestamp.
  static func date(from timestamp: String) -> Date? {
    withFractionalSeconds.date(from: timestamp) ?? withoutFractionalSeconds.date(from: timestamp)
  }

  /// `date` in the backend's format, with milliseconds.
  static func string(from date: Date) -> String {
    withFractionalSeconds.string(from: date)
  }
}
