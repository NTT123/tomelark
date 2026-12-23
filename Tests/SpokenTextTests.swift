import Foundation
import Testing

@testable import Tomelark

@Suite struct SpokenTextTests {
    private func spoken(_ text: String, _ language: String = "en-US") -> String {
        SpokenText.from(text, language: language).split(separator: " ").joined(separator: " ").replacingOccurrences(
            of: " ,", with: ","
        )
        .replacingOccurrences(of: " .", with: ".").replacingOccurrences(of: "\u{ad}", with: "")
    }

    @Test(arguments: [
        ("In 306 or 1,250.", "In three hundred six or one thousand two hundred fifty."),
        ("Agent 007 paid 2.5 of 3.", "Agent zero zero seven paid two point five of three."),
        (
            "In 1878, 1905, 1800, 2007 and 2026.",
            "In eighteen seventy-eight, nineteen oh five, eighteen hundred, two thousand seven and twenty twenty-six."
        ),
        (
            "the 1890s, the '20s, 1914-1918",
            "the eighteen nineties, the twenties, nineteen fourteen to nineteen eighteen"
        ),
        (
            "the 21st, 3rd and 112th, and the 2d of June",
            "the twenty-first, third and one hundred twelfth, and the second of June"
        ),
        ("On March 4, 1881, and by 12 May", "On March fourth, eighteen eighty-one, and by the twelfth of May"),
        ("The 1st of April, every 4th of July", "the first of April, every fourth of July"),
        (
            "Oct. 31 at 10:30, 5:05 p.m. and 7:00",
            "October thirty-first at ten thirty, five oh five p.m. and seven o'clock"
        ),
        (
            "$5.50, $1, £1,000, $2.5 million",
            "five dollars fifty, one dollar, one thousand pounds, two point five million dollars"
        ),
        (
            "for £3 10s. 6d. a week, or £2 5 s.",
            "for three pounds ten shillings six pence a week, or two pounds five shillings"
        ),
        (
            "50% of 3 1/2 miles, or ¾ of 20 km",
            "fifty percent of three and a half miles, or three quarters of twenty kilometers"
        ),
        (
            "20° at 1 m, 90 mph and 5 lbs. of tea",
            "twenty degrees at one meter, ninety miles per hour and five pounds of tea"
        ),
        ("No. 7 on p. 45. No. I won't.", "number seven on page forty-five. No. I won't."),
        ("Dr. Watson, Capt. Nemo and DR. JEKYLL", "Doctor Watson, Captain Nemo and Doctor JEKYLL"),
        ("Mr. Holmes of Baker St., near St. James's", "Mr. Holmes of Baker Street, near Saint James's"),
        ("M. Defarge met Robert M. Smith.", "Monsieur Defarge met Robert M Smith."),
        ("M. Gardiner.", "M Gardiner."),
        ("J. P. Morgan, Ph.D., of the U.S. army", "J P Morgan, P H D, of the U S army"),
        ("Smith & Co., bread, &c., i.e. food", "Smith and Co., bread, et cetera, that is food"),
        ("Henry VIII, Louis XIV's son, Part II and I", "Henry the eighth, Louis the fourteenth's son, Part two and I"),
        ("CHAPTER XLII. VIOLET, I'LL VIEW IT ILL", "CHAPTER forty-two. VIOLET, I'LL VIEW IT ILL"),
        ("SCP-173 and two MTFs, Mr. X", "S C P- one hundred seventy-three and two M T F's, Mr. X"),
        ("Hmm. SHH! NOT ME, W-what a D-Day, re-read it", "Hmm. SHH! NOT ME, what a D-Day, re-read it"),
    ])
    func writesOutWhatIsShort(_ text: String, _ written: String) { #expect(spoken(text) == written) }

    @Test func leavesOtherLanguagesAlone() {
        #expect(spoken("Dr. Meier, 1.250 km", "de-DE") == "Dr. Meier, eintausendzweihundertfünfzig km")
        #expect(spoken("5.6.2026", "de-DE").hasPrefix("fünf sechs"))
    }
}
