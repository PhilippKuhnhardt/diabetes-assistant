"""Marks from the iPhone app: stored once by id with the server's context, readable through the read API, and
announced to the Claude Code trigger with their id and note."""

import base64
import io
import json
import os
import urllib.error
import uuid
from unittest import mock

from app.services import feedback
from tests.test_integration import ServerTestCase

JPEG = b"\xff\xd8\xff\xe0" + b"synthetic" * 10


def mark(mark_id: str, **extra) -> dict:
    return {
        "id": mark_id,
        "at": "2026-09-23T12:30:00+02:00",
        "note": "Zu früh nachgespritzt",
        "screen": "Heute",
        "app_version": "0.1 (1)",
        "device": "iPhone, iOS 26.2",
        "shown": {"glucose": {"glucose_mgdl": 182}},
        "screenshot": base64.b64encode(JPEG).decode(),
        **extra,
    }


class FeedbackMarkTests(ServerTestCase):
    def test_a_mark_is_stored_once_with_context_and_screenshot(self):
        mark_id = str(uuid.uuid4())
        answer = self.request("/api/marks", method="POST", body=mark(mark_id))
        self.assertEqual(answer, {"id": mark_id, "new": True, "trigger": False})
        again = self.request("/api/marks", method="POST", body=mark(mark_id, note="anders"))
        self.assertFalse(again["new"])
        stored = self.request(f"/api/v1/marks?id={mark_id}")
        self.assertEqual(stored["note"], "Zu früh nachgespritzt")
        self.assertEqual(stored["shown"], {"glucose": {"glucose_mgdl": 182}})
        self.assertTrue(stored["screenshot"])
        self.assertIn("glucose", stored["server_context"])
        self.assertIn("on_board", stored["server_context"])
        self.assertIsNone(stored["trigger"])
        rows = self.request("/api/v1/marks?from=2026-09-23&to=2026-09-23")["rows"]
        self.assertEqual([row["id"] for row in rows], [mark_id])
        self.assertEqual(self.request("/api/v1/marks?from=2026-09-24&to=2026-09-24")["rows"], [])
        with self.assertRaises(urllib.error.HTTPError) as error:
            self.request(f"/api/v1/marks?id={uuid.uuid4()}")
        self.assertEqual(error.exception.code, 404)
        self.assertEqual(feedback.screenshot(mark_id), JPEG)

    def test_invalid_marks_are_refused(self):
        for bad in (
            mark("not-a-uuid"),
            mark(str(uuid.uuid4()), at="2026-09-23T12:30:00"),
            mark(str(uuid.uuid4()), screenshot="bm90IGEganBlZw=="),
            mark(str(uuid.uuid4()), screenshot="%%%"),
            mark(str(uuid.uuid4()), unknown=1),
            mark(str(uuid.uuid4()), note="x" * 4001),
        ):
            with self.assertRaises(urllib.error.HTTPError) as error:
                self.request("/api/marks", method="POST", body=bad)
            self.assertEqual(error.exception.code, 400)

    def test_the_trigger_gets_the_mark_and_keeps_its_answer(self):
        mark_id = str(uuid.uuid4())
        self.request("/api/marks", method="POST", body=mark(mark_id, screenshot=None))
        os.environ["MARK_TRIGGER_URL"] = "https://api.anthropic.com/v1/claude_code/routines/trig_test/fire"
        os.environ["MARK_TRIGGER_TOKEN"] = "test-token"
        answer = io.BytesIO(json.dumps({"claude_code_session_url": "https://claude.ai/code/session_test"}).encode())
        with mock.patch("app.services.feedback.urllib.request.urlopen") as urlopen:
            urlopen.return_value.__enter__.return_value = answer
            result = feedback.fire(mark_id)
        request = urlopen.call_args.args[0]
        self.assertEqual(request.full_url, os.environ["MARK_TRIGGER_URL"])
        self.assertEqual(request.get_header("Authorization"), "Bearer test-token")
        self.assertEqual(request.get_header("Anthropic-beta"), feedback.TRIGGER_BETA)
        text = json.loads(request.data)["text"]
        self.assertIn(mark_id, text)
        self.assertIn("Zu früh nachgespritzt", text)
        self.assertIn("Screenshot: no", text)
        self.assertEqual(result["session_url"], "https://claude.ai/code/session_test")
        self.assertEqual(self.request(f"/api/v1/marks?id={mark_id}")["trigger"]["session_url"], result["session_url"])

    def test_the_trigger_only_goes_to_claude(self):
        os.environ["MARK_TRIGGER_TOKEN"] = "test-token"
        for url in ("https://example.com/v1/claude_code/routines/trig/fire", ""):
            os.environ["MARK_TRIGGER_URL"] = url
            self.assertIsNone(feedback.trigger_config())
