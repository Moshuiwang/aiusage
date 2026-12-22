from __future__ import annotations

import json
import unittest
from datetime import datetime

from ai_usage_widget.mswusage_claude import build_report


FORBIDDEN_MARKERS = [
    ".claude",
    ".codex",
    ".jsonl",
    "/Users/",
    "/home/",
    "~",
    "secret prompt text",
    "secret response text",
]


class TestMSWusageClaude(unittest.TestCase):
    def test_hourly_and_daily_model_breakdowns_keep_only_the_latest_cache_split(self) -> None:
        def event(minute: int, model: str, **extra: object) -> str:
            return json.dumps({
                "type": "assistant",
                "timestamp": f"2026-06-05T01:{minute:02}:00Z",
                "message": {
                    "id": model,
                    "model": model,
                    "usage": {
                        "input_tokens": 10, "output_tokens": 5,
                        "cache_creation_input_tokens": 20, "cache_read_input_tokens": 7,
                        **extra,
                    },
                },
            })

        split = "cache_creation_1h_tokens"
        report = build_report([
            event(4, "claude-opus", cache_creation={"ephemeral_1h_input_tokens": 8}),
            event(1, "claude-opus", cache_creation={"ephemeral_1h_input_tokens": 15}),
            event(2, "claude-sonnet", cache_creation={"ephemeral_1h_input_tokens": 99}),
            event(3, "claude-haiku", cache_creation={"ephemeral_1h_input_tokens": -5}),
        ], timezone="UTC")
        self.assertEqual(report["collector"]["counts"]["exact_duplicate"], 1)
        for period in ("hourly", "daily"):
            with self.subTest(period=period):
                bucket, = report[period]
                self.assertEqual(bucket["event_count"], 3)
                self.assertEqual(bucket["cache_creation_tokens"], 60)
                self.assertEqual(bucket["total_tokens"], 126)
                self.assertNotIn(split, bucket)
                models = {row["model"]: row for row in bucket["model_breakdowns"]}
                self.assertEqual(models["claude-opus"].get(split), 8)
                self.assertEqual(models["claude-sonnet"].get(split), 20)
                self.assertNotIn(split, models["claude-haiku"])
                for row in models.values():
                    self.assertEqual(row["cache_creation_tokens"], 20)
                    self.assertEqual(row["total_tokens"], 42)

    def test_missing_or_zero_cache_split_keeps_identical_report_bytes(self) -> None:
        usage = {"input_tokens": 10, "cache_creation_input_tokens": 20}
        row = {
            "type": "assistant", "timestamp": "2026-06-05T01:00:00Z",
            "message": {"model": "claude-opus", "usage": usage},
        }
        now = datetime.fromisoformat("2026-06-05T02:00:00+00:00")
        baseline = build_report([json.dumps(row)], timezone="UTC", now=now)
        self.assertNotIn("cache_creation_1h_tokens", json.dumps(baseline))
        for cache_creation in (None, [], {"ephemeral_5m_input_tokens": 20}, {"ephemeral_1h_input_tokens": 0}):
            with self.subTest(cache_creation=cache_creation):
                usage["cache_creation"] = cache_creation
                report = build_report([json.dumps(row)], timezone="UTC", now=now)
                self.assertEqual(json.dumps(report), json.dumps(baseline))

    def test_cache_split_does_not_change_fallback_event_identity(self) -> None:
        row = {
            "type": "assistant", "timestamp": "2026-06-05T01:00:00Z",
            "message": {"model": "claude-opus", "usage": {"cache_creation_input_tokens": 20}},
        }
        original = json.dumps(row)
        row["message"]["usage"]["cache_creation"] = {"ephemeral_1h_input_tokens": 8}
        report = build_report([original, json.dumps(row)], timezone="UTC")
        self.assertEqual(report["collector"]["counts"]["exact_duplicate"], 1)
        self.assertEqual(report["hourly"][0]["model_breakdowns"][0].get("cache_creation_1h_tokens"), 8)

    def test_explicit_coverage_excludes_older_events_from_report(self) -> None:
        def event(timestamp: str, message_id: str, total: int) -> str:
            return json.dumps({
                "type": "assistant",
                "timestamp": timestamp,
                "requestId": f"request-{message_id}",
                "message": {
                    "id": message_id,
                    "usage": {"input_tokens": total, "output_tokens": 0},
                },
            })

        report = build_report(
            [
                event("2026-07-11T01:00:00Z", "before", 999),
                event("2026-07-12T01:00:00Z", "inside", 100),
            ],
            timezone="Asia/Shanghai",
            now=datetime.fromisoformat("2026-07-13T00:00:00+08:00"),
            coverage_start=datetime.fromisoformat("2026-07-12T00:00:00+08:00"),
        )

        self.assertEqual([row["date"] for row in report["daily"]], ["2026-07-12"])
        self.assertEqual(report["daily"][0]["total_tokens"], 100)

    def test_build_report_dedupes_assistant_message_by_message_id_and_request_id(self) -> None:
        lines = [
            json.dumps({
                "type": "assistant",
                "timestamp": "2026-06-05T01:00:00Z",
                "requestId": "req-1",
                "message": {
                    "id": "msg-1",
                    "model": "claude-opus",
                    "usage": {
                        "input_tokens": 100,
                        "output_tokens": 10,
                        "cache_creation_input_tokens": 0,
                        "cache_read_input_tokens": 0,
                    },
                    "content": "secret response text",
                },
            }),
            json.dumps({
                "type": "assistant",
                "timestamp": "2026-06-05T01:02:00Z",
                "requestId": "req-1",
                "message": {
                    "id": "msg-1",
                    "model": "claude-opus",
                    "usage": {
                        "input_tokens": 150,
                        "output_tokens": 20,
                        "cache_creation_input_tokens": 0,
                        "cache_read_input_tokens": 0,
                    },
                    "content": "secret response text",
                },
            }),
            json.dumps({
                "type": "assistant",
                "timestamp": "2026-06-05T02:00:00Z",
                "requestId": "req-2",
                "message": {
                    "id": "msg-2",
                    "model": "claude-sonnet",
                    "usage": {
                        "input_tokens": 10,
                        "output_tokens": 5,
                        "cache_creation_input_tokens": 7,
                        "cache_read_input_tokens": 8,
                    },
                },
                "prompt": "secret prompt text",
            }),
        ]

        report = build_report(
            lines,
            timezone="Asia/Shanghai",
            now=datetime.fromisoformat("2026-06-05T12:00:00+08:00"),
        )

        self.assertEqual(report["schema_version"], 1)
        self.assertEqual(report["source"], "mswusage_claude")
        self.assertEqual(report["provenance"], "mswusage_claude_assistant_usage")
        self.assertEqual([row["hour"] for row in report["hourly"]], [
            "2026-06-05T09:00:00+08:00",
            "2026-06-05T10:00:00+08:00",
        ])
        self.assertEqual([row["total_tokens"] for row in report["hourly"]], [170, 30])
        self.assertEqual(report["daily"][0]["total_tokens"], 200)
        self.assertEqual(report["daily"][0]["event_count"], 2)
        self.assertTrue(report["collector"]["scan_complete"])
        self.assertEqual(report["collector"]["mode"], "full-rescan")
        self.assertEqual(report["collector"]["counts"]["exact_duplicate"], 1)
        self.assertRegex(report["collector"]["report_digest"], r"^[0-9a-f]{64}$")
        output = json.dumps(report, ensure_ascii=False, sort_keys=True)
        for marker in FORBIDDEN_MARKERS:
            with self.subTest(marker=marker):
                self.assertNotIn(marker, output)


if __name__ == "__main__":
    unittest.main()
