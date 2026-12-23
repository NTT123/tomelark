import Foundation
import Testing

@testable import Tomelark

@Suite struct TextSegmenterTests {
    private func cut(_ text: String) -> [String] { TextSegmenter.segments(title: "", paragraphs: [text]).map(\.speech) }

    @Test func cutsWhereSentencesEnd() {
        let one = "The ferryman looked at the coin for a long time before he put it into his pocket."
        let two = "Then he untied the rope, and the boat slid out into the dark without a sound."
        #expect(cut(one + " " + two) == [one, two])
        #expect(cut("“Yes.” She nodded. “Let's go!”") == ["Yes. She nodded. Let's go!"])
        // In the middle of a sentence: dots, a question, and Mr.
        #expect(
            cut(
                "The old man looked at the girl in front of him for a very long time... and then he slowly shook his head."
            ).count == 1)
        #expect(
            cut(
                "“Who are you, and what are you doing in my boat at this hour of the night?” asked the old man at the oars."
            ).count == 1)
        #expect(
            cut(
                "For more than thirty years nobody in the valley had dared to ask Mr. Tully about the bell in the lake."
            ).count == 1)
        #expect(
            cut(
                "The letter was from Capt. J. H. Tully, who had lived for more than thirty years at No. 7 in the old village street."
            ).count == 1)
        #expect(
            cut(
                "“Will you take me across the lake tonight, whatever the weather is?” she asked him. “No. I will not do that for any money, and neither will he.”"
            ).count == 2)
        #expect(
            cut("他慢慢地抬起头来看着远方的天空和山峰心里想着很久以前的事情也想着那些再也回不来的人和那条河。那天晚上没有月亮路上一个人也没有他走了很久才看见远处有一点灯光在风里轻轻地摇晃着像是在等他回家。").count
                == 2)
    }

    @Test func cleansWhatIsSpoken() {
        #expect(cut("“Don’t,” she said — (quietly) — “*please*…”") == ["Don't, she said, quietly, please…"])
        #expect(cut("* * *") == [] && cut("—") == [])
        #expect(cut("From 1914–1918, 2—3 times") == ["From 1914-1918, 2-3 times"])
    }

    @Test func cutsEndlessText() {
        let long =
            Array(repeating: "and the river went on, and the night went on", count: 30).joined(separator: ", ") + "."
        checkSegments([long, long + " " + long, String(repeating: "a", count: 1450), "", "👨‍👩‍👧 hello", ". . . well"])
        #expect(cut(long).count == 3)
    }

    @Test func findsParagraphs() {
        let ref = ChapterRef(url: URL(string: "https://a.b/c")!, title: "Chapter 1", number: 1)
        let track = Track(Chapter(ref: ref, paragraphs: ["One.", "***", "Three."]))
        #expect(track.segments[track.index(ofParagraph: 1)].paragraph == 2)
        #expect(track.index(ofParagraph: 0) == 0 && track.index(ofParagraph: 99) == 0)
    }
}
