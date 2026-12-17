"""A toy model that speaks the openai protocol, for testing the afk panel without using up limits."""
import json, re, time, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
ANSWER = """The type is called `proto.FilePutResult`, but the name is cut short in the call. I fixed one line:

```go
var res proto.FilePutResult
```

The build passes, and the `internal/daemon` tests are green."""
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['content-length'])))
        self.send_response(200); self.send_header('content-type', 'text/event-stream'); self.end_headers()
        def out(delta, why=None):
            self.wfile.write(b'data: ' + json.dumps({'id': 'x', 'object': 'chat.completion.chunk', 'model': 'm', 'choices': [{'index': 0, 'delta': delta, 'finish_reason': why}]}).encode() + b'\n\n'); self.wfile.flush()
        last = body['messages'][-1]
        if last['role'] == 'user' and 'no tools' not in json.dumps(last, ensure_ascii=False) and body.get('tools'):
            out({'role': 'assistant', 'tool_calls': [{'index': 0, 'id': 'c1', 'type': 'function', 'function': {'name': 'bash', 'arguments': json.dumps({'command': 'sleep 1.5; pwd'})}}]}); out({}, 'tool_calls')
        else:
            for w in re.findall(r'\s*\S+', ANSWER): out({'content': w}); time.sleep(.05)
            out({}, 'stop')
        self.wfile.write(b'data: {"id":"x","choices":[],"usage":{"prompt_tokens":1200,"completion_tokens":80}}\n\ndata: [DONE]\n\n')
ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1]) if len(sys.argv) > 1 else 8399), H).serve_forever()
