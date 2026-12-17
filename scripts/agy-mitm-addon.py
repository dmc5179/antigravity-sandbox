"""mitmproxy addon for sanitized Antigravity CLI request capture."""

import json
import os

from mitmproxy import http


DUMMY = os.environ.get("CAPTURE_API_KEY", "")
OUTPUT = "/capture/requests.jsonl"


def _alpn(value):
    return value.decode("ascii") if value else None


def _write(flow: http.HTTPFlow):
    request = flow.request
    dummy_headers = [
        name.lower()
        for name, value in request.headers.items(multi=True)
        if DUMMY and DUMMY in value
    ]
    dummy_query = [
        name
        for name, value in request.query.items(multi=True)
        if DUMMY and DUMMY in value
    ]
    body = request.get_text(strict=False) or ""
    record = {
        "method": request.method,
        "scheme": request.scheme,
        "host": request.pretty_host,
        "port": request.port,
        "path": request.path.split("?", 1)[0],
        "query_names": sorted(set(request.query.keys())),
        "header_names": sorted(name.lower() for name in request.headers.keys()),
        "dummy_header_names": sorted(set(dummy_headers)),
        "dummy_query_names": sorted(set(dummy_query)),
        "dummy_in_body": bool(DUMMY and DUMMY in body),
        "status": flow.response.status_code if flow.response else None,
        "request_http_version": request.http_version,
        "response_http_version": flow.response.http_version if flow.response else None,
        "client_alpn": _alpn(flow.client_conn.alpn),
        "server_alpn": _alpn(flow.server_conn.alpn) if flow.server_conn else None,
        "error": str(flow.error) if flow.error else None,
    }
    with open(OUTPUT, "a", encoding="utf-8") as stream:
        stream.write(json.dumps(record, sort_keys=True) + "\n")


def response(flow: http.HTTPFlow):
    _write(flow)


def error(flow: http.HTTPFlow):
    _write(flow)
