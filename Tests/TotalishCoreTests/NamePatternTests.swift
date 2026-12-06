import Foundation
import Testing
@testable import TotalishCore

@Test func globMatchesStarAndQuestionMark() {
    let jpg = NamePattern("*.jpg")
    #expect(jpg.matches("photo.jpg"))
    #expect(jpg.matches(".jpg"))
    #expect(!jpg.matches("photo.jpeg"))
    #expect(!jpg.matches("photo.jpg.bak"))
    #expect(!jpg.matches("jpg"))

    let report = NamePattern("report-*")
    #expect(report.matches("report-2026.pdf"))
    #expect(report.matches("report-"))
    #expect(!report.matches("my report-2026.pdf"))

    let question = NamePattern("img_??.png")
    #expect(question.matches("img_01.png"))
    #expect(!question.matches("img_1.png"))
    #expect(!question.matches("img_001.png"))

    // A `*` may have to give back characters: backtracking.
    #expect(NamePattern("*a*b").matches("xaxbxab"))
    #expect(!NamePattern("*a*b").matches("xaxbxa"))
    #expect(NamePattern("a*b*c").matches("abbbc"))
    #expect(NamePattern("***").matches("anything"))
    #expect(NamePattern("*").matches(""))
    #expect(!NamePattern("?").matches(""))
}

@Test func globWithoutWildcardsMatchesTheWholeName() {
    #expect(NamePattern("Makefile").matches("Makefile"))
    #expect(!NamePattern("Make").matches("Makefile"))
}

@Test func globIgnoresCase() {
    #expect(NamePattern("*.JPG").matches("photo.jpg"))
    #expect(NamePattern("*.jpg").matches("PHOTO.JPG"))
    #expect(NamePattern("ÜBER*").matches("über uns.txt"))
}

@Test func globHandlesSpacesAndSpecialCharacters() {
    #expect(NamePattern("my file*.txt").matches("My File (1).txt"))
    #expect(!NamePattern("my file*.txt").matches("myfile.txt"))
    #expect(NamePattern("*[1].txt").matches("a[1].txt"))
    #expect(!NamePattern("*[1].txt").matches("a1.txt")) // brackets are literal, not character classes
    #expect(NamePattern("a.b").matches("a.b"))
    #expect(!NamePattern("a.b").matches("axb")) // so is the dot
    #expect(NamePattern("*'s \"$*").matches("it's \"$HOME\".sh"))
    #expect(NamePattern("?").matches("👍"))
    // Names may contain the wildcard characters themselves.
    #expect(NamePattern("*").matches("*a"))
    #expect(NamePattern("what?").matches("what?"))
    // macOS hands out decomposed names (e + combining accent); typed patterns are precomposed.
    #expect(NamePattern("caf\u{E9}*").matches("cafe\u{301}.txt"))
    #expect(NamePattern("caf?.txt").matches("cafe\u{301}.txt"))
}

@Test func globAcceptsSeveralPatterns() {
    let images = NamePattern("*.jpg; *.png;;")
    #expect(images.matches("a.jpg"))
    #expect(images.matches("b.PNG"))
    #expect(!images.matches("c.gif"))
    // Only `;` separates: a space is part of the pattern.
    #expect(!NamePattern("*.jpg *.png").matches("a.jpg"))
    #expect(NamePattern("*.jpg *.png").matches("a.jpg b.png"))
}

@Test func emptyPatternMatchesNothing() {
    for text in ["", "   ", ";", " ; ; "] {
        let pattern = NamePattern(text, containing: true)
        #expect(pattern.isEmpty)
        #expect(!pattern.matches("a.txt"))
        #expect(!pattern.matches(""))
    }
    #expect(!NamePattern("*").isEmpty)
}

@Test func containingPatternMatchesAnywhereUnlessItHasWildcards() {
    let plain = NamePattern("rep", containing: true)
    #expect(plain.matches("Annual Report.pdf"))
    #expect(plain.matches("rep"))
    #expect(!plain.matches("summary.pdf"))
    #expect(NamePattern("my f", containing: true).matches("oh my file.txt"))

    // With a wildcard the pattern is taken as written.
    let glob = NamePattern("rep*", containing: true)
    #expect(glob.matches("report.pdf"))
    #expect(!glob.matches("Annual Report.pdf"))

    // Decided per pattern.
    let mixed = NamePattern("*.jpg;draft", containing: true)
    #expect(mixed.matches("a.jpg"))
    #expect(mixed.matches("my draft 2.txt"))
    #expect(!mixed.matches("a.jpg.txt"))
}

@Test func patternNeverMatchesTheParentLink() {
    func item(_ url: URL, parent: Bool = false) -> FileItem {
        FileItem(url: url, name: parent ? ".." : url.lastPathComponent, isDirectory: parent, isHidden: false,
                 size: 0, modified: nil, isParentLink: parent)
    }
    let all = NamePattern("*")
    #expect(!all.matches(item(URL(fileURLWithPath: "/tmp"), parent: true)))
    #expect(!all.matches(item(.remote(host: "workserver", path: "/home"), parent: true)))
    #expect(all.matches(item(URL(fileURLWithPath: "/tmp/a b.txt"))))

    // Remote entries match by their name, like local ones.
    let remote = item(.remote(host: "workserver", path: "/home/mira/My Projects/notes 1.TXT"))
    #expect(NamePattern("notes ?.txt").matches(remote))
    #expect(!NamePattern("my*").matches(remote)) // the folder is not part of the name
}
