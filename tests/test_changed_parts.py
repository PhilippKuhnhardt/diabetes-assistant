"""Which parts CI checks and deploys for a set of changed files (scripts/changed_parts.py)."""

import unittest

from scripts.changed_parts import parts


class ChangedPartsTests(unittest.TestCase):
    def test_each_kind_of_change_runs_its_checks(self):
        for files, server, ios in (
            (["ios/App/TodayView.swift", "ios/README.md"], False, True),
            (["docs/features.md", "AGENTS.md", "ios/README.md"], False, False),
            (["web/ui/entry.tsx"], True, False),
            (["app/server.py"], True, True),
            (["core/diabetes-core/src/day.rs", "docs/features.md"], True, True),
            (["core/build_ios.py"], False, True),
            ([".github/workflows/tests.yml"], True, True),
            (["pnpm-lock.yaml"], True, False),
            ([], False, False),
        ):
            with self.subTest(files=files):
                self.assertEqual(parts(files), {"server": server, "ios": ios})


if __name__ == "__main__":
    unittest.main()
