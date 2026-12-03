import unittest
import xml.etree.ElementTree as ET

from profile_simulator import export_queries


class ProfileExportTests(unittest.TestCase):
    def test_statistics_track_without_heap_schema(self):
        toc = ET.fromstring("""<trace-toc><run number="1"><data><table schema="os-log"/></data>
            <tracks><track name="Allocations"><details><detail name="Statistics" kind="table"/>
            </details></track></tracks></run></trace-toc>""")
        self.assertEqual(export_queries(toc, "allocations"), [
            ("Allocations.Statistics", '/trace-toc/run[@number="1"]/tracks/track[@name="Allocations"]/details/detail[@name="Statistics"]')
        ])
        self.assertEqual(export_queries(toc, "cpu"), [])
        toc.find(".//detail").set("kind", "chart")
        self.assertEqual(export_queries(toc, "allocations"), [])

    def test_native_tables_and_run_selection(self):
        toc = ET.fromstring("""<trace-toc><run number="1"><data><table schema="time-profile"/>
            <table schema="heap-events"/></data></run><run number="2">
            <data><table schema="heap-other"/></data></run></trace-toc>""")
        for slug, schema in [("cpu", "time-profile"), ("allocations", "heap-events")]:
            self.assertEqual(export_queries(toc, slug), [
                (schema, f'/trace-toc/run[@number="1"]/data/table[@schema="{schema}"]')
            ])
        self.assertEqual(export_queries(ET.fromstring("<trace-toc/>"), "allocations"), [])
