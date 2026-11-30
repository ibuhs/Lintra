// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Foundation

enum GuestPassword {
    static let minimumLength = 4

    static func isValid(_ password: String) -> Bool {
        password.count >= minimumLength && password.utf8.count <= 72 && !password.utf8.contains(0)
    }

    static func hash(_ password: String, salt: String = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))) -> String {
        let password = Array(password.utf8)
        let saltBytes = Array(salt.utf8)
        var initial = SHA512()
        initial.update(data: password)
        initial.update(data: saltBytes)
        let alternate = Array(SHA512.hash(data: password + saltBytes + password))
        initial.update(data: repeated(alternate, count: password.count))
        var length = password.count
        while length > 0 {
            initial.update(data: length & 1 == 1 ? alternate : password)
            length >>= 1
        }
        var digest = Array(initial.finalize())

        var passwordHash = SHA512()
        for _ in password { passwordHash.update(data: password) }
        let p = repeated(Array(passwordHash.finalize()), count: password.count)
        var saltHash = SHA512()
        for _ in 0..<(16 + Int(digest[0])) { saltHash.update(data: saltBytes) }
        let s = repeated(Array(saltHash.finalize()), count: saltBytes.count)

        for round in 0..<5000 {
            var hash = SHA512()
            let odd = round & 1 == 1
            hash.update(data: odd ? p : digest)
            if round % 3 != 0 { hash.update(data: s) }
            if round % 7 != 0 { hash.update(data: p) }
            hash.update(data: odd ? digest : p)
            digest = Array(hash.finalize())
        }

        let alphabet = Array("./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
        var result = Array("$6$\(salt)$".utf8)
        for index in 0..<21 {
            let a = 22 * index % 63
            let b = (a + 21) % 63
            let c = (a + 42) % 63
            let word = Int(digest[a]) << 16 | Int(digest[b]) << 8 | Int(digest[c])
            for shift in [0, 6, 12, 18] { result.append(alphabet[word >> shift & 63]) }
        }
        result.append(alphabet[Int(digest[63]) & 63])
        result.append(alphabet[Int(digest[63]) >> 6])
        return String(decoding: result, as: UTF8.self)
    }

    private static func repeated(_ bytes: [UInt8], count: Int) -> [UInt8] {
        (0..<count).map { bytes[$0 % bytes.count] }
    }
}
