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
@testable import FirebaseAuth
import Foundation
import Testing

/// TOTP request and response formats. The Auth emulator doesn't support TOTP, so these check
/// the JSON against upstream's.
struct MultiFactorTests {
  private let configuration = AuthRequestConfiguration(apiKey: "key", appID: "app")

  private func json(_ value: some Encodable) throws -> [String: Any] {
    let data = try JSONEncoder().encode(value)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  @Test func startingTOTPEnrollmentSendsAnEmptyObject() throws {
    let request = StartMFAEnrollmentRequest(idToken: "token", totpEnrollmentInfo: .init(),
                                            requestConfiguration: configuration)
    let body = try json(request)
    #expect(body["idToken"] as? String == "token")
    #expect((body["totpEnrollmentInfo"] as? [String: Any])?.isEmpty == true)
    #expect(body["phoneEnrollmentInfo"] == nil)
  }

  @Test func finishingTOTPEnrollmentSendsTheSessionAndCode() throws {
    let request = FinalizeMFAEnrollmentRequest(
      idToken: "token", displayName: "Authenticator",
      totpVerificationInfo: .init(sessionInfo: "session", verificationCode: "123456"),
      requestConfiguration: configuration
    )
    let body = try json(request)
    #expect(body["displayName"] as? String == "Authenticator")
    let info = try #require(body["totpVerificationInfo"] as? [String: Any])
    #expect(info["sessionInfo"] as? String == "session")
    #expect(info["verificationCode"] as? String == "123456")
    #expect(body["phoneVerificationInfo"] == nil)
  }

  @Test func totpSignInSendsTheEnrollmentIDBesideTheCode() throws {
    let request = FinalizeMFASignInRequest(
      mfaPendingCredential: "pending", mfaEnrollmentID: "enrollment",
      totpVerificationInfo: .init(verificationCode: "654321"),
      requestConfiguration: configuration
    )
    let body = try json(request)
    #expect(body["mfaPendingCredential"] as? String == "pending")
    #expect(body["mfaEnrollmentId"] as? String == "enrollment")
    #expect((body["totpVerificationInfo"] as? [String: Any])?["verificationCode"] as? String
      == "654321")
  }

  @Test func readsTheTOTPSecret() throws {
    let json = """
      {"totpSessionInfo": {"sharedSecretKey": "SECRET", "verificationCodeLength": 6,
        "hashingAlgorithm": "SHA1", "periodSec": 30, "sessionInfo": "session",
        "finalizeEnrollmentTime": "2026-11-02T10:00:00.123456Z"}}
      """
    let response = try JSONDecoder().decode(StartMFAEnrollmentResponse.self, from: Data(json.utf8))
    let info = try #require(response.totpSessionInfo)
    #expect(info.sharedSecretKey == "SECRET")
    #expect(info.verificationCodeLength == 6)
    #expect(info.periodSec == 30)
    #expect(info.finalizeEnrollmentTime != nil)
  }

  // MARK: Timestamps (upstream 13.3.0, #17036 and #17039)

  /// 2026-11-09T14:40:00Z. Protobuf timestamps in JSON have 0, 3, 6 or 9 fractional digits,
  /// and milliseconds are kept.
  private static let timestamps: [(String, TimeInterval)] = [
    ("2026-11-09T14:40:00Z", 1_794_235_200),
    ("2026-11-09T14:40:00.123Z", 1_794_235_200.123),
    ("2026-11-09T14:40:00.123456Z", 1_794_235_200.123),
    ("2026-11-09T14:40:00.123456789Z", 1_794_235_200.123),
  ]

  /// Not RFC 3339 timestamps: no time, no time zone, not a string.
  private static let invalidTimestamps = [#""""#, #""not a date""#, #""2026-11-09""#,
                                          #""2026-11-09T14:40:00""#, "1794235200", "null"]

  @Test(arguments: timestamps)
  func readsAnEnrollmentDate(timestamp: String, expected: TimeInterval) throws {
    let json = #"{"mfaEnrollmentId": "t", "totpInfo": {}, "enrolledAt": "\#(timestamp)"}"#
    let enrollment = try JSONDecoder().decode(AuthProtoMFAEnrollment.self, from: Data(json.utf8))
    let date = try #require(enrollment.enrolledAt)
    #expect(abs(date.timeIntervalSince1970 - expected) < 0.001)
    let factor = try #require(MultiFactor(user: nil, enrollments: [enrollment]).enrolledFactors.first)
    #expect(factor.enrollmentDate == date)
  }

  @Test(arguments: invalidTimestamps)
  func anInvalidEnrollmentDateIsNil(timestamp: String) throws {
    let json = #"{"mfaEnrollmentId": "t", "enrolledAt": \#(timestamp)}"#
    let enrollment = try JSONDecoder().decode(AuthProtoMFAEnrollment.self, from: Data(json.utf8))
    #expect(enrollment.mfaEnrollmentID == "t")
    #expect(enrollment.enrolledAt == nil)
  }

  /// A user saved with its enrollments reads their dates back.
  @Test func anEnrollmentDateIsKeptWhenSaved() throws {
    let json = #"{"mfaEnrollmentId": "t", "enrolledAt": "2026-11-09T14:40:00Z"}"#
    let enrollment = try JSONDecoder().decode(AuthProtoMFAEnrollment.self, from: Data(json.utf8))
    #expect(enrollment.enrolledAt?.timeIntervalSince1970 == 1_794_235_200)
    let saved = try JSONDecoder().decode(AuthProtoMFAEnrollment.self,
                                         from: JSONEncoder().encode(enrollment))
    #expect(saved.enrolledAt == enrollment.enrolledAt)
  }

  @Test(arguments: timestamps)
  func readsATOTPEnrollmentDeadline(timestamp: String, expected: TimeInterval) throws {
    let json = #"{"totpSessionInfo": {"sharedSecretKey": "SECRET", "finalizeEnrollmentTime": "\#(timestamp)"}}"#
    let response = try JSONDecoder().decode(StartMFAEnrollmentResponse.self, from: Data(json.utf8))
    let deadline = try #require(response.totpSessionInfo?.finalizeEnrollmentTime)
    #expect(abs(deadline.timeIntervalSince1970 - expected) < 0.001)
  }

  @Test(arguments: invalidTimestamps)
  func anInvalidTOTPEnrollmentDeadlineIsNil(timestamp: String) throws {
    let json = #"{"totpSessionInfo": {"sharedSecretKey": "SECRET", "finalizeEnrollmentTime": \#(timestamp)}}"#
    let response = try JSONDecoder().decode(StartMFAEnrollmentResponse.self, from: Data(json.utf8))
    let info = try #require(response.totpSessionInfo)
    #expect(info.sharedSecretKey == "SECRET")
    #expect(info.finalizeEnrollmentTime == nil)
  }

  /// Upstream 13.3.0 (#17036): the settings for entering the secret by hand, and the deadline.
  @Test func aTOTPSecretHasItsSettings() {
    let deadline = Date(timeIntervalSince1970: 1_794_235_200)
    let secret = TOTPSecret(secretKey: "SECRET", hashingAlgorithm: "SHA1", codeLength: 6,
                            codeIntervalSeconds: 30, enrollmentCompletionDeadline: deadline,
                            sessionInfo: nil)
    #expect(secret.hashingAlgorithm == "SHA1")
    #expect(secret.codeLength == 6)
    #expect(secret.codeIntervalSeconds == 30)
    #expect(secret.enrollmentCompletionDeadline == deadline)
  }

  @Test func aTOTPResponseWithoutASecretFails() {
    // Upstream #16904: this crashed.
    let json = #"{"totpSessionInfo": {"verificationCodeLength": 6}}"#
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(StartMFAEnrollmentResponse.self, from: Data(json.utf8))
    }
  }

  @Test func qrCodeURLsEscapeTheLabel() throws {
    let secret = TOTPSecret(secretKey: "SECRET", hashingAlgorithm: "SHA1", codeLength: 6,
                            codeIntervalSeconds: 30, enrollmentCompletionDeadline: nil,
                            sessionInfo: nil)
    let url = secret.generateQRCodeURL(withAccountName: "a@example.com", issuer: "My App")
    #expect(url == "otpauth://totp/My%20App:a@example.com" +
      "?secret=SECRET&issuer=My%20App&algorithm=SHA1&digits=6")
    #expect(URL(string: url) != nil)
    #expect(secret.sharedSecretKey() == "SECRET")
  }

  @Test func enrollmentsKeepTheirKindWhenSaved() throws {
    let json = """
      [{"mfaEnrollmentId": "p", "phoneInfo": "+15550000000"},
       {"mfaEnrollmentId": "t", "totpInfo": {}, "displayName": "Authenticator"},
       {"phoneInfo": "+15550000001"}]
      """
    let enrollments = try JSONDecoder().decode([AuthProtoMFAEnrollment].self, from: Data(json.utf8))
    let saved = try JSONDecoder().decode([AuthProtoMFAEnrollment].self,
                                         from: JSONEncoder().encode(enrollments))
    #expect(saved == enrollments)
    let factors = MultiFactor(user: nil, enrollments: saved).enrolledFactors
    // The last one has no enrollment ID and is skipped.
    #expect(factors.map(\.factorID) == ["phone", "totp"])
    #expect(factors[1] is TOTPMultiFactorInfo)
    #expect(factors[1].displayName == "Authenticator")
  }
}
