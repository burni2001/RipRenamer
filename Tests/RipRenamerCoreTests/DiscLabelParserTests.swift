import Testing
@testable import RipRenamerCore

@Suite struct DiscLabelParserTests {
    @Test func makeMKVSeriesFile() {
        let label = DiscLabelParser.parse("Doctor Who Series 4 Disc 1_t00.mkv")
        #expect(label == DiscLabel(title: "Doctor Who", season: 4, disc: 1, titleIndex: 0))
    }

    @Test func upperCaseDiscLabelWithCombinedSeasonAndDisc() {
        let label = DiscLabelParser.parse("BREAKING_BAD_S1_D2")
        #expect(label == DiscLabel(title: "Breaking Bad", season: 1, disc: 2))
    }

    @Test func authoringToolLabelWithPalAndDisc() {
        let label = DiscLabelParser.parse("NINJA_SCROLL_PAL B1_t03.mkv")
        #expect(label == DiscLabel(title: "Ninja Scroll", disc: 1, titleIndex: 3))
        #expect(DiscLabelParser.parse("PAL JOEY").title == "Pal Joey")
        #expect(DiscLabelParser.parse("Alien NTSC").title == "Alien")
    }

    @Test func ripCopyNumberIsSplitOffAndKept() {
        let generic = DiscLabelParser.parse("title #2_t03.mkv")
        #expect(generic == DiscLabel(title: "title", titleIndex: 3, ripCopy: 2))
        let named = DiscLabelParser.parse("SG1_S8_D1 #2_t00")
        #expect(named == DiscLabel(title: "Sg1", season: 8, disc: 1, titleIndex: 0, ripCopy: 2))
        #expect(DiscLabelParser.parse("title_t03.mkv").ripCopy == nil)
    }

    @Test func mediaFormatWordsAreDroppedFromTheTitle() {
        let label = DiscLabelParser.parse("Stargate_SG1_BR_S8D1_t00.mkv")
        #expect(label == DiscLabel(title: "Stargate SG1", season: 8, disc: 1, titleIndex: 0))
        #expect(DiscLabelParser.parse("Show UHD S2 D3").title == "Show")
        #expect(DiscLabelParser.parse("Show Blu-ray S2 D3").title == "Show")
    }

    @Test func movieLabel() {
        let label = DiscLabelParser.parse("THE_MATRIX")
        #expect(label == DiscLabel(title: "The Matrix"))
    }

    @Test func germanStaffelAndYear() {
        let label = DiscLabelParser.parse("Doctors Diary (2008) Staffel 2 DVD 3_t12.mkv")
        #expect(label == DiscLabel(title: "Doctors Diary", year: 2008, season: 2, disc: 3, titleIndex: 12))
    }

    @Test func sceneStyleName() {
        let label = DiscLabelParser.parse("Rambo.2008.mkv")
        #expect(label.title == "Rambo")
        #expect(label.year == 2008)
        #expect(label.season == nil)
    }

    @Test func titleStartingWithSIsNotASeason() {
        let label = DiscLabelParser.parse("SCREAM_4")
        #expect(label.season == nil)
        #expect(label.title == "Scream 4")
    }
}

@Suite struct DiscLabelSpecialsTests {
    @Test func completeSpecials() {
        let label = DiscLabelParser.parse("Doctor Who The Complete Specials Disc 1_t02.mkv")
        #expect(label == DiscLabel(title: "Doctor Who", season: 0, disc: 1, titleIndex: 2))
    }

    @Test func germanKomplettbox() {
        let label = DiscLabelParser.parse("Doctor Who - Staffel 9 - Komplettbox - Disc 1_t00.mkv")
        #expect(label == DiscLabel(title: "Doctor Who", season: 9, disc: 1, titleIndex: 0))
    }

    @Test func completeSeriesBox() {
        let label = DiscLabelParser.parse("FUTURAMA_THE_COMPLETE_SEASON_3_D1")
        #expect(label.title == "Futurama")
        #expect(label.season == 3)
        #expect(label.disc == 1)
    }
}

@Suite struct SeriesNameVariantTests {
    @Test func lettersAndDigitsMatchWithAndWithoutHyphen() {
        #expect(MovieMatcher.similarity("Stargate SG1", "Stargate SG-1") == 1)
        #expect(SeriesNameSearch.queries(for: "Stargate SG1").contains("Stargate SG-1"))
    }
}
