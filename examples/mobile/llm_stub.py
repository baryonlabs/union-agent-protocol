"""A stand-in for llm-os's OpenAI-compatible API, for the end-to-end scripts
and the benchmark.

    python3 examples/mobile/llm_stub.py [PORT] [--delay SECONDS] [--words N]

POST /v1/chat/completions answers with a fixed greeting; with "stream": true
it sends it word by word as server-sent events, ending with `data: [DONE]`.
Like vLLM and llm-os it speaks HTTP/1.1 with a chunked body, one chunk per
event, `--delay` apart (default 0.05 s). `--words N` makes the reply N words
long. No model, no network access, no keys.
"""
import argparse
import json
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ARGS = None


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        if self.path != "/v1/chat/completions":
            self.send_error(404)
            return
        body = json.loads(self.rfile.read(int(self.headers["content-length"])))
        text = "hello phone (model=%s, %d msgs)" % (body.get("model"), len(body["messages"]))
        if ARGS.words:
            text = " ".join("w%d" % i for i in range(ARGS.words))
        if body.get("stream"):
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.send_header("transfer-encoding", "chunked")
            self.end_headers()
            for word in text.split(" "):
                chunk = {"choices": [{"delta": {"content": word + " "}}]}
                self.chunk(b"data: " + json.dumps(chunk).encode() + b"\n\n")
                if ARGS.delay:
                    time.sleep(ARGS.delay)
            self.chunk(b"data: [DONE]\n\n")
            self.wfile.write(b"0\r\n\r\n")
            self.wfile.flush()
            return
        out = json.dumps({"choices": [{"message": {"role": "assistant", "content": text}}]}).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def chunk(self, data):
        self.wfile.write(b"%x\r\n" % len(data) + data + b"\r\n")
        self.wfile.flush()

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("port", type=int, nargs="?", default=18099)
    p.add_argument("--delay", type=float, default=0.05)
    p.add_argument("--words", type=int, default=0)
    ARGS = p.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Handler)
    print("LLM stand-in on http://127.0.0.1:%d/v1" % ARGS.port, flush=True)
    server.serve_forever()
