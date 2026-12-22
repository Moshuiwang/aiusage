from __future__ import annotations

import io
import json
import os
import tempfile
import tracemalloc
import unittest
from contextlib import redirect_stdout
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from ai_usage_widget import mswusage_claude, mswusage_codex
from ai_usage_widget.cli import main


LOG_SOURCES = (
    ("claude", mswusage_claude, mswusage_claude.read_local_claude_jsonl_lines, "projects"),
    ("codex", mswusage_codex, mswusage_codex.read_local_codex_jsonl_lines, "sessions"),
)
FILE_BOUNDARY = '{"type":"mswusage_file_boundary"}'


def _usage_line(
    agent: str, at: datetime, total: int, *, compact: bool = False, text: str = "",
) -> str:
    if agent == "claude":
        row = {
            "type": "assistant",
            "message": {"id": f"msg-{total}", "usage": {"input_tokens": total}},
        }
    else:
        row = {"payload": {"type": "token_count", "info": {"last_token_usage": {"input_tokens": total}}}}
    row["timestamp"] = at.isoformat()
    row["text"] = text
    return json.dumps(row, ensure_ascii=False, separators=(",", ":") if compact else None)


class LocalLogStreamingTests(unittest.TestCase):
    def test_only_cr_and_lf_split_records_including_codex_archives(self) -> None:
        at = datetime(2026, 7, 16, tzinfo=timezone.utc)
        for agent, module, read_lines, directory in LOG_SOURCES:
            for compressed in (False, True) if agent == "codex" else (False,):
                with self.subTest(agent=agent, compressed=compressed), tempfile.TemporaryDirectory() as tmp:
                    root = Path(tmp)
                    folder = root / ("archived_sessions" if compressed else directory)
                    folder.mkdir()
                    rows = [
                        _usage_line(agent, at + timedelta(minutes=i), i, compact=i % 2 == 0,
                                    text="first\u2028second\u0085third")
                        for i in range(1, 5)
                    ]
                    content = rows[0] + "\n" + rows[1] + "\r\n" + rows[2] + "\r" + rows[3]
                    if compressed:
                        (folder / "usage.jsonl.zst").touch()
                        with patch.object(module, "_open_zstd_text", return_value=io.StringIO(content, newline=None)):
                            lines = list(read_lines(root))
                    else:
                        (folder / "usage.jsonl").write_bytes(content.encode("utf-8"))
                        lines = list(read_lines(folder if agent == "claude" else root))
                    report = module.build_report(lines, timezone="UTC")
                    self.assertEqual([row["total_tokens"] for row in report["daily"]], [10])
                    self.assertEqual(lines, [FILE_BOUNDARY, *rows])

    def test_prefilter_keeps_json_escaped_markers_and_codex_context(self) -> None:
        at = datetime(2026, 7, 16, tzinfo=timezone.utc)
        for agent, module, read_lines, directory in LOG_SOURCES:
            with self.subTest(agent=agent), tempfile.TemporaryDirectory() as tmp:
                folder = Path(tmp) / directory
                folder.mkdir()
                line = _usage_line(agent, at, 17)
                if agent == "claude":
                    records = [line.replace("assistant", r"\u0061ssistant").replace("usage", r"\u0075sage")]
                else:
                    records = [
                        r'{"type":"\u0073ession_meta","payload":{"id":"known-session"}}',
                        '{"type": "turn_context", "payload": {"model": "gpt-example"}}',
                        line.replace("token_count", r"\u0074oken_count"),
                    ]
                (folder / "usage.jsonl").write_bytes("\n".join(records).encode("utf-8"))
                lines = read_lines(folder if agent == "claude" else Path(tmp))
                report = module.build_report(lines, timezone="UTC")
                self.assertEqual([row["total_tokens"] for row in report["daily"]], [17])
                if agent == "codex":
                    self.assertEqual(report["sessions"][0]["session_id"], "known-session")
                    self.assertEqual(report["daily"][0]["model_breakdowns"][0]["model"], "gpt-example")

    def test_irrelevant_log_volume_has_small_peak_memory(self) -> None:
        at = datetime(2026, 7, 16, tzinfo=timezone.utc)
        noise = ('{"text":"' + "x" * 4096 + '"}\n').encode("utf-8")
        for agent, _, read_lines, directory in LOG_SOURCES:
            with self.subTest(agent=agent), tempfile.TemporaryDirectory() as tmp:
                folder = Path(tmp) / directory
                folder.mkdir()
                expected = []
                for i in range(4):
                    line = _usage_line(agent, at, i + 1)
                    expected.extend([FILE_BOUNDARY, line])
                    (folder / f"usage-{i}.jsonl").write_bytes(noise * 1024 + line.encode("utf-8"))
                diagnostics = {}
                tracemalloc.start()
                try:
                    lines = list(read_lines(folder if agent == "claude" else Path(tmp), diagnostics=diagnostics))
                    _, peak = tracemalloc.get_traced_memory()
                finally:
                    tracemalloc.stop()
                self.assertLess(peak, len(noise) * 4 * 1024 // 16, f"{agent} peak = {peak:,} bytes")
                self.assertEqual(lines, expected)
                self.assertEqual(diagnostics, {"files_scanned": 4, "read_errors": 0})

    def test_cli_discards_entire_bad_file_and_reports_incomplete_scan(self) -> None:
        at = datetime(2026, 7, 16, tzinfo=timezone.utc)
        for agent, _, read_lines, directory in LOG_SOURCES:
            with self.subTest(agent=agent), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                folder = root / directory
                folder.mkdir()
                bad = _usage_line(agent, at, 300).encode("utf-8")
                good = _usage_line(agent, at, 17)
                (folder / "a-bad.jsonl").write_bytes(bad + b"\n" + b"ordinary text\n" * 4096 + b"\xff\n")
                (folder / "b-good.jsonl").write_text(good, encoding="utf-8")
                self.assertEqual(list(read_lines(folder if agent == "claude" else root)), [FILE_BOUNDARY, good])

                args = [f"mswusage-{agent}", "--mode", "full-rescan", "--timezone", "UTC", "--json"]
                if agent == "codex":
                    args += ["--codex-home", str(root)]
                output = io.StringIO()
                with patch.dict(os.environ, {"CLAUDE_CONFIG_DIR": str(root)}), redirect_stdout(output):
                    self.assertEqual(main(args), 0)
                report = json.loads(output.getvalue())
                self.assertEqual([row["total_tokens"] for row in report["daily"]], [17])
                self.assertEqual(report["collector"]["counts"]["read_errors"], 1)
                self.assertFalse(report["collector"]["scan_complete"])

    def test_manual_commands_resolve_mode_and_file_cutoff(self) -> None:
        cases = (
            ([], "incremental"),
            (["--coverage-start", "2026-07-16T00:00:00Z"], "full-rescan"),
            (["--mode", "incremental", "--coverage-start", "2026-07-16T00:00:00Z"], "incremental"),
            (["--mode", "full-rescan"], "full-rescan"),
        )
        for agent, suffix in (("claude", "claude_jsonl_lines"), ("codex", "codex_jsonl_lines"),
                              ("antigravity", "antigravity_events")):
            for flags, mode in cases:
                with self.subTest(agent=agent, flags=flags):
                    output = io.StringIO()
                    before = datetime.now(timezone.utc)
                    with patch(f"ai_usage_widget.cli.read_local_{suffix}", return_value=[]) as reader:
                        with redirect_stdout(output):
                            self.assertEqual(main([f"mswusage-{agent}", "--json", *flags]), 0)
                    cutoff = reader.call_args.kwargs["modified_since"]
                    collector = json.loads(output.getvalue())["collector"]
                    self.assertEqual(collector["mode"], mode)
                    if mode == "incremental":
                        self.assertEqual(collector["lookback_hours"], 48.0)
                        self.assertLessEqual(before - timedelta(hours=49), cutoff)
                        self.assertLessEqual(cutoff, datetime.now(timezone.utc) - timedelta(hours=48))
                    else:
                        self.assertIsNone(cutoff)
                        self.assertIsNone(collector["lookback_hours"])
