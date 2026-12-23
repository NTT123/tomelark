import Foundation
import Testing

@testable import Tomelark

@Suite struct TokenizerTests {
    private let tokenizer = Tokenizer(letters: ["'", "a", "b", "c", "e", "h", "n", "o", "r", "t", "u", "é"])

    @Test func turnsTextIntoTokens() {
        // ^ 1, _ 2, comma 3, full stop 4, question mark 5, then the letters
        #expect(tokenizer.encode("A bat!") == [1, 7, 2, 8, 7, 15, 4])
        // f is unknown, and ö loses its dots.
        #expect(tokenizer.encode("“Café?!” — (nöt…)") == [1, 9, 7, 17, 5, 12, 13, 15, 4])
        #expect(tokenizer.encode("can’t . , a") == [1, 9, 7, 12, 6, 15, 4, 7, 4])
        #expect(tokenizer.encode("天地 !") == [1])
    }

    @Test func readsWordsBySound() throws {
        let file = temporaryFolder().appending(path: "words.txt")
        try "beta B EH\ncan't K T\ncat K EH T\ncats K Z\nt T EH\nzoo Z".write(
            to: file, atomically: true, encoding: .utf8)
        // The letters are 6 to 15, and the sounds 16 to 20.
        let tokenizer = Tokenizer(
            letters: ["'", "a", "b", "c", "e", "n", "o", "s", "t", "z"], sounds: ["B", "EH", "K", "T", "Z"],
            words: Pronunciations(file))
        #expect(tokenizer.encode("Cat, beta zoo") == [1, 18, 17, 19, 3, 16, 17, 2, 20, 4])
        #expect(tokenizer.encode("CATS CAN’T") == [1, 18, 20, 2, 18, 19, 4])
        #expect(tokenizer.encode("cät's tabs") == [1, 18, 17, 19, 6, 13, 2, 14, 7, 8, 13, 4])
        #expect(tokenizer.encode("t t’s a") == [1, 19, 17, 2, 14, 6, 13, 2, 7, 4])
    }
}
