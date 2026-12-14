from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch

import transit_knowledge as knowledge


class TransitDocumentsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.files = knowledge.make_documents()

    def page(self, name):
        self.assertTrue(name in self.files, f"Missing transit document: {name}")
        return self.files[name]

    def test_knowledge_update_covers_only_the_public_corpus_with_a_compact_filter(self):
        config = (knowledge.ROOT / ".cnb.yml").read_text("utf-8")
        options = config.split("type: knowledge:update", 1)[1]
        include = re.search(r"^ +include:\n((?: +- \S+\n)+)", options, re.M)
        self.assertIsNotNone(include)
        patterns = [line.strip()[2:] for line in include[1].splitlines()]
        actual = {
            path.relative_to(knowledge.ROOT).as_posix()
            for pattern in patterns for path in knowledge.ROOT.glob(pattern)
        }
        expected = {
            "README.md", "SUPPORTEDCARDS.md", "assets/gallery/BRAND_SOURCES.md",
            "third_party/railmapgen_palette/README.md", "docs/LINE_ASSETS.md",
            "docs/CNB.md", "docs/ARCHITECTURE.md", "docs/NATIVE_SESSION_CONTRACT.md",
            "docs/REFERENCE_DATA_TOOLING.md", "docs/CITY_DATABASE_UPDATE.md",
            "docs/MIGRATION.md", "docs/GALLERY.md",
        }
        expected.update(f"docs/transit-data/{name}" for name in self.files)
        self.assertEqual(actual, expected)
        # CNB sends one comma-separated string. Keep within the size verified
        # when creating this repository's index, not a presumed platform limit.
        self.assertLessEqual(len(",".join(patterns).encode()), 246)

    def test_latest_station_codes_and_chongqing_light_and_dark_artwork(self):
        nanjing = self.page("tu/region-7.md")
        self.assertIn("3010000700EF | 3号线 | 上秦淮西", nanjing)
        self.assertIn("3010000F00DF | 5号线 | 东山香樟园", nanjing)
        self.assertIn("3010000400F1 | 10号线 | 东麒路", nanjing)
        self.assertIn("302004002C | 4号线 | 锡士路", self.page("tu/region-24.md"))
        self.assertIn("690000010001 | 云巴1号线 | 成渝高铁站", self.page("tu/region-38.md"))
        chongqing = self.page("lines/6900.md")
        self.assertIn("云巴1号线 | metro | 15", chongqing)
        suffixes = [f"{number:02d}" for number in range(1, 30)]
        for suffix in suffixes + ["03_Konggang", "50", "51", "56", "72"]:
            for theme in ["", "_black"]:
                self.assertIn(f"/6900/6900_Line_{suffix}{theme}.svg", chongqing)

    def test_new_lines_have_independent_record_counts_and_station_sources(self):
        fuzhou = self.page("lines/3910.md")
        self.assertRegex(fuzhou, r"TU 福州 3910 \| 6号线 \| metro \| 21 \|")
        self.assertIn("滨海快线", fuzhou)
        self.assertIn("F1线", fuzhou)
        self.assertIn("3910_Line_F1.svg", fuzhou)
        self.assertIn("../tu/region-", fuzhou)
        xiamen = self.page("lines/3930.md")
        self.assertRegex(xiamen, r"TU 厦门 3930 \| 4号线 \| metro \| 12 \|")
        self.assertRegex(xiamen, r"TU 厦门 3930 \| BRT \| brt \| 45 \|")
        self.assertIn("3930_Line_21.svg", xiamen)
        self.assertNotIn("9号线 | metro", xiamen)
        self.assertIn("3930_Line_09.svg", xiamen)

    def test_raw_line_names_sort_by_number_without_rewriting_any_label(self):
        page = self.page("lines/1000.md")
        self.assertLess(page.index("| 2号线 | metro"), page.index("| 10号线 | metro"))
        self.assertLess(page.index("| 2号线 | —"), page.index("| 10号线 | —"))
        self.assertIn("| S2/宁马线 | metro", self.page("lines/3010.md"))

    def test_city_statistics_keep_the_link_back_to_the_station_evidence(self):
        page = self.page("lines/3910.md")
        self.assertIn("[万寿", page)
        self.assertIn("39100651", page)
        self.assertIn("39100647", page)
        self.assertIn("推算", page)
        self.assertIn("39300408", self.page("lines/3930.md"))
        self.assertIn("官任 `39300618`", self.page("lines/3930.md"))

    def test_artwork_summary_counts_files_only_once(self):
        directory = knowledge.ROOT / "assets/Line_Icon"
        all_files = set(directory.rglob("*.svg"))
        dark = set(directory.rglob("*_black.svg"))
        index = self.page("README.md")
        self.assertIn(f"{len(all_files - dark)} 个常规 SVG", index)
        self.assertIn(f"{len(dark)} 个深色 SVG", index)
        self.assertIn("跨城共用时只计一次", index)
        self.assertIn("暂未登记线路图标或配色", self.page("lines/1610.md"))

    def test_shared_icons_resolve_to_the_owning_file_with_aliases(self):
        nanjing = self.page("lines/3010.md")
        self.assertIn("S4/宁滁线", nanjing)
        self.assertIn("assets/Line_Icon/3750/3750_Line_0E.svg", nanjing)
        self.assertIn("assets/Line_Icon/5810/5810_Line_60.svg", self.page("lines/5880.md"))
        self.assertIn("assets/Line_Icon/5840/5840_Line_62.svg", self.page("lines/5840.md"))

    def test_cu_codes_remain_separate_and_dark_files_exist(self):
        shanghai = self.page("lines/2900.md")
        self.assertIn("TU 上海 2900", shanghai)
        self.assertIn("CU 上海 2000", shanghai)
        self.assertIn("2900_Line_01_black.svg", shanghai)
        self.assertNotIn("2000_Line_", shanghai)
        self.assertIn("metro_logo_beijing.svg", self.page("lines/metro.md"))
        self.assertIn("lines/2900.md", self.page("README.md"))

    def test_bus_lookup_keys_retain_origin_without_duplicating_shenzhen_history(self):
        beijing = self.page("bus/1000.md")
        self.assertIn("100004430001", beijing)
        self.assertIn("德茂庄", beijing)
        self.assertIn("M0.S.c", beijing)
        shenzhen = self.page("bus/5840.md")
        self.assertIn("518020", shenzhen)
        self.assertIn("东部公交", shenzhen)
        self.assertNotIn("24000002", shenzhen)
        self.assertTrue(any("| 5180 | 24000002 | M292 | 1 | 1735675200000 |" in text
                            for name, text in self.files.items() if name.startswith("cu/bus_routes-5180-")))

    def test_missing_or_changed_artwork_cannot_pass_as_the_indexed_svg(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with patch.object(knowledge, "ROOT", root):
                svg = root / "assets/Line_Icon/1000/a.svg"
                svg.parent.mkdir(parents=True)
                with self.assertRaises(FileNotFoundError):
                    knowledge.artwork_link(svg)
                svg.write_bytes(b"<svg>\r\n</svg>")
                initial = knowledge.artwork_link(svg)
                svg.write_bytes(b"<svg>\n</svg>")
                self.assertEqual(initial, knowledge.artwork_link(svg))
                svg.write_bytes(b"<svg><path/></svg>")
                self.assertNotEqual(initial, knowledge.artwork_link(svg))
