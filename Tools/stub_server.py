#!/usr/bin/env python3
"""Local stand-in for the Messages API, for verifying what Margin sends. NOT an AI.

Saves every request's image and JSON under verification/raw/, checks the request shape, and streams a canned reply
that says it is a stub.    usage: stub_server.py [outdir] [port]
"""
import base64, hashlib, json, os, struct, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

OUT = sys.argv[1] if len(sys.argv) > 1 else "verification/raw"
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8787
os.makedirs(OUT, exist_ok=True)
N = [max([int(f[:2]) for f in os.listdir(OUT) if f[:2].isdigit()] or [0])]
FAIL = {"next": None}

REPLY = r"""**[Local test stub, not an AI answer]** I received a {w}×{h} px image ({n} user turn{s}).

Sample math to exercise the renderer: the Bellman equation is

$$V_\pi(s) = \sum_{{s'}} \Pr(s' \mid s, \pi(s))\left( r(s' \mid s, \pi(s)) + \gamma V_\pi(s') \right)$$

- Discount $\gamma \in [0, 1)$ bounds the sum by $\frac{{R}}{{1-\gamma}}$.
- Vector form: $\mathbf{{v}} = (I - \gamma P)^{{-1}} \mathbf{{r}}$, so $\mathbb{{E}}[G] = \max_a Q^*(s, a)$.

$$V(S_1) = \max \begin{{cases}} 2 + 0.5\,V(S_3) & \text{{Down}} \\ -4 + 0.5\,V(S_1) & \text{{Up}} \end{{cases}}$$
"""


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):  # /fail/429 makes the next request fail
        if self.path.startswith("/fail/"):
            FAIL["next"] = self.path.split("/")[-1]
        self.send_response(200); self.end_headers(); self.wfile.write(b"ok")

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["content-length"])))
        N[0] += 1
        code, FAIL["next"] = FAIL["next"], None
        if code and code != "drop":
            self.send_response(int(code)); self.send_header("content-type", "application/json"); self.end_headers()
            self.wfile.write(json.dumps({"type": "error", "error": {"type": "x", "message": "simulated"}}).encode()); return
        imgs = [b for m in body["messages"] if isinstance(m["content"], list) for b in m["content"] if b.get("type") == "image"]
        pngs = [base64.b64decode(b["source"]["data"]) for b in imgs]
        shas = [hashlib.sha256(p).hexdigest()[:16] for p in pngs]
        for k, (p, d) in enumerate(zip(pngs, shas)):
            open(f"{OUT}/{N[0]:02d}-{k}-{d}.png", "wb").write(p)
        w, h = struct.unpack(">II", pngs[-1][16:24])
        sha = " ".join(shas)
        slim = json.loads(json.dumps(body))
        for m in slim["messages"]:
            if isinstance(m["content"], list):
                for b in m["content"]:
                    if b.get("type") == "image":
                        d = base64.b64decode(b["source"]["data"])
                        b["source"]["data"] = f"<{len(d)} bytes sha {hashlib.sha256(d).hexdigest()[:16]}>"
        slim["_headers"] = {k: self.headers.get(k) for k in ("anthropic-version", "anthropic-beta", "content-type")}
        json.dump(slim, open(f"{OUT}/{N[0]:02d}.json", "w"), indent=1)
        users = sum(m["role"] == "user" for m in body["messages"])
        print(f"#{N[0]} {w}x{h} sha={sha} images={len(imgs)} msgs={[m['role'] for m in body['messages']]}", flush=True)

        self.send_response(200); self.send_header("content-type", "text/event-stream"); self.end_headers()

        def ev(o):
            self.wfile.write(f"event: {o['type']}\ndata: {json.dumps(o)}\n\n".encode()); self.wfile.flush()
        try:
            ev({"type": "message_start", "message": {"id": "msg_stub", "type": "message", "role": "assistant", "content": []}})
            ev({"type": "content_block_start", "index": 0, "content_block": {"type": "thinking", "thinking": "", "signature": ""}})
            ev({"type": "content_block_delta", "index": 0, "delta": {"type": "signature_delta", "signature": f"stub-sig-{N[0]}"}})
            ev({"type": "content_block_stop", "index": 0})
            ev({"type": "content_block_start", "index": 1, "content_block": {"type": "text", "text": ""}})
            text = REPLY.format(w=w, h=h, n=users, s="" if users == 1 else "s")
            for k, i in enumerate(range(0, len(text), 12)):
                if code == "drop" and k == 10:
                    return
                ev({"type": "content_block_delta", "index": 1, "delta": {"type": "text_delta", "text": text[i:i + 12]}})
                time.sleep(0.015)
            ev({"type": "content_block_stop", "index": 1})
            ev({"type": "message_delta", "delta": {"stop_reason": "end_turn"}, "usage": {"output_tokens": 1}})
            ev({"type": "message_stop"})
        except BrokenPipeError:
            print(f"#{N[0]} client closed stream", flush=True)


ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
