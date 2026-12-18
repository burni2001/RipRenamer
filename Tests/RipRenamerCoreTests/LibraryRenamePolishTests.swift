import Foundation
import Testing
@testable import RipRenamerCore

private func marked(_ old: String, _ new: String) -> String {
    NameDiff.segments(old: old, new: new).map { $0.changed ? "[\($0.text)]" : $0.text }.joined()
}

@Test func nameDiffMarksInsertedTokens() {
    #expect(marked("Heat.1995.1080p.BluRay-boe.mkv", "Heat.1995.German.DL.1080p.BluRay-boe.mkv")
            == "Heat.1995.[German.DL].1080p.BluRay-boe.mkv")
}

@Test func nameDiffMarksReplacedTokens() {
    #expect(marked("Heat.1995.1080p.BluRay.x264-SPARKS.mkv", "Heat.1995.1080p.BluRay.x264-boe.mkv")
            == "Heat.1995.1080p.BluRay.x264-[boe].mkv")
    #expect(marked("The Matrix (1999)", "Matrix.1999.German.DL") == "Matrix.1999.[German.DL]")
}

@Test func nameDiffUnchangedAndEmpty() {
    let same = NameDiff.segments(old: "A.B.C", new: "A.B.C")
    #expect(same == [NameDiff.Segment("A.B.C", changed: false)])
    #expect(NameDiff.segments(old: "", new: "A.B") == [NameDiff.Segment("A.B", changed: true)])
    #expect(NameDiff.segments(old: "A", new: "") == [])
}

private func tagged(_ choice: ReleaseTagChoice?, group: String?, settingsTag: String = "boe", tagOn: Bool = true) -> String {
    var options = SceneNameOptions()
    options.releaseTag = tagOn
    var builder = SceneNameBuilder(tag: settingsTag, options: options)
    LibraryRenamer.applyTag(choice, group: group, to: &builder)
    return builder.movieName(title: "Heat", year: 1995, edition: nil, quality: Quality(resolution: "1080p", source: "BluRay", video: "AVC", audio: nil, language: nil))
}

@Test func releaseTagChoices() {
    // Automatic: a foreign group stays, an own or missing tag becomes the Settings tag.
    #expect(tagged(nil, group: "SPARKS").hasSuffix("-SPARKS"))
    #expect(tagged(nil, group: "boe", settingsTag: "xyz").hasSuffix("-xyz"))
    #expect(tagged(nil, group: nil).hasSuffix("-boe"))
    // Use my tag replaces a foreign group and works even with the tag switched off in Settings.
    #expect(tagged(.mine, group: "SPARKS").hasSuffix("-boe"))
    #expect(tagged(.mine, group: nil, tagOn: false).hasSuffix("-boe"))
    // Keep original keeps any group, also an own one, and adds none when there was none.
    #expect(tagged(.keepOriginal, group: "BOE", settingsTag: "xyz").hasSuffix("-BOE"))
    #expect(!tagged(.keepOriginal, group: nil).contains("-boe"))
    // None and Custom.
    #expect(!tagged(.noTag, group: "SPARKS").contains("SPARKS"))
    #expect(!tagged(.noTag, group: nil).hasSuffix("-boe"))
    #expect(tagged(.custom("GRP"), group: "SPARKS").hasSuffix("-GRP"))
}

@Test func checkAllOnlyTouchesVisibleCheckableRows() {
    func movie(_ name: String, _ status: LibraryMovie.Status) -> LibraryMovie {
        var movie = LibraryMovie(video: URL(fileURLWithPath: "/x/\(name).mkv"), folder: nil,
                                 parsed: MovieNameParser.parse(name))
        movie.status = status
        return movie
    }
    var rows = [movie("a", .rename), movie("b", .check), movie("c", .conflict),
                movie("d", .unchanged), movie("e", .check), movie("f", .rename)]
    let visible = Set(rows.filter { $0.status != .unchanged && $0.video.lastPathComponent != "f.mkv" }.map(\.id))
    let pending: Set<URL> = [rows[4].id]

    RowChecking.setAll(true, in: &rows, visible: visible, pending: pending)
    #expect(rows.map(\.include) == [true, true, nil, nil, nil, nil])
    #expect(rows[1].willRename)

    RowChecking.setAll(false, in: &rows, visible: visible, pending: pending)
    #expect(rows.map(\.include) == [false, false, nil, nil, nil, nil])
    #expect(!rows[0].willRename)
}
