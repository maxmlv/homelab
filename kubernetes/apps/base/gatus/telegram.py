"""Sends Gatus alerts to Telegram.

Gatus's own alert types can't put each check on its own line next to a custom layout.
Once https://github.com/TwiN/gatus/pull/1883 is released, Gatus can do this without a helper.
"""
import html
import json
import os
import re
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer

API = os.environ.get("TELEGRAM_API", "https://api.telegram.org")
TOKEN = os.environ["TELEGRAM_BOT_TOKEN"].strip()
CHAT_ID = os.environ["TELEGRAM_CHAT_ID"].strip()
RUNBOOK = os.environ["RUNBOOK"]


def layout(alert):
    """Builds the message from the lines that config.yaml sends."""
    status, name, description, checks, errors = alert.split("\n", 4)
    section, _, sentence = description.partition(": ")
    lines = [
        f'{status} · <b>{html.escape(name)}</b> · <a href="{RUNBOOK}#{html.escape(section)}">Runbook</a>',
        html.escape(sentence),
        "",
        "<b>Condition results</b>",
    ]
    for check in re.split(r", (?=[✅❌] - `)", checks):
        lines.append(re.sub(r"`(.*)`", r"<code>\1</code>", html.escape(check)))
    errors = errors.strip().replace('\\"', '"')[:1000]
    if errors:
        lines += ["", f"<code>{html.escape(errors)}</code>"]
    return "\n".join(lines)


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        alert = self.rfile.read(int(self.headers["Content-Length"])).decode()
        message = {
            "chat_id": CHAT_ID,
            "text": layout(alert),
            "parse_mode": "HTML",
            "link_preview_options": {"is_disabled": True},
        }
        request = urllib.request.Request(
            f"{API}/bot{TOKEN}/sendMessage",
            json.dumps(message).encode(),
            {"Content-Type": "application/json"},
        )
        # Gatus logs an error answer, and tries a DOWN alert again at the next check
        try:
            with urllib.request.urlopen(request, timeout=8):
                code, answer = 200, "sent"
        except urllib.error.HTTPError as error:
            code, answer = 502, f"Telegram: {error.read().decode(errors='replace')}"
        except OSError as error:
            code, answer = 502, f"Telegram can't be reached: {error}"
        self.send_response(code)
        self.end_headers()
        self.wfile.write(answer.encode())


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", 8081), Handler).serve_forever()
