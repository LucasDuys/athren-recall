"""Loopback-only, guest-only message list. Record displayed view numbers, never text."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import html
import re
import sys
import time

if Path.home() != Path("/Users/admin") or not (Path.home() / ".recall-lab-ready").is_file():
    raise SystemExit("Use the disposable lab guest")
port, nonce, overlap, reverse, trace, source = sys.argv[1:7]
if not re.fullmatch(r"[a-z0-9]{7}", nonce):
    raise SystemExit("Invalid marker")
offset = 160 if "long" in sys.argv[7:] else 0
padding = ["offscreen " + nonce] * (1 + offset)
rows = padding + Path(source).read_text().splitlines() + padding
items = "".join(
    '<div role="listitem"' + (f' id="row-{i}"' if "repeated" in sys.argv[7:] else "") + ">" + html.escape(value) + "</div>"
    for i, value in enumerate(rows)
)
page = f"""<!doctype html><meta charset="utf-8"><title>Local chat fixture</title>
<style>body {{font:16px system-ui; margin:0; display:grid; grid-template-columns:30% 70%;}}
main, aside {{padding:15px}} #feed {{height:432px;overflow:auto;scrollbar-width:none;}}
#feed div {{height:64px;box-sizing:border-box;padding:12px 0 0 16px;}}
textarea {{width:90%;margin-top:24px}}</style>
<aside aria-label="Inbox">Other conversations<br>private sidebar {nonce}</aside>
<main><h3>Notes</h3><section id="feed" role="log" aria-label="Messages">{items}</section>
<textarea>unsent draft {nonce}</textarea></main>
<script>
const feed=document.getElementById('feed');
let current=-1;
function advance(){{
    if(current===4)return;
    const step=++current;
    const index={'4-step' if reverse == 'reverse' else 'step'};
    const first={offset}+index*{3 if overlap == 'overlap' else 6};
    feed.scrollTop=first*64+40;
    requestAnimationFrame(()=>{{
        const bounds=feed.getBoundingClientRect();
        const visible=[...feed.children].filter(row=>{{
            const r=row.getBoundingClientRect();
            return r.top>=bounds.top && r.bottom<=bounds.bottom;
        }});
        if(visible.length===6 && visible[0]===feed.children[first+1])
            fetch('/view/'+step,{{method:'POST'}});
    }});
}}
window.addEventListener('keydown', e=>{{ if(['PageUp','PageDown'].includes(e.key)){{e.preventDefault();advance();}} }});
feed.addEventListener('wheel', e=>{{e.preventDefault();advance();}},{{passive:false}});
let start=null;
feed.addEventListener('mousedown', e=>{{e.preventDefault();start=e.clientY;}});
window.addEventListener('mouseup', e=>{{if(start!==null && Math.abs(e.clientY-start)>30)advance();start=null;}});
advance();
</script>""".encode()


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path != "/recall-fixture-chat.html":
            return self.send_error(404)
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(page)))
        self.end_headers()
        self.wfile.write(page)

    def do_POST(self):
        if not re.fullmatch(r"/view/[0-4]", self.path):
            return self.send_error(404)
        with Path(trace).open("a") as out:
            out.write(f"{self.path[-1]} {time.time_ns() // 1_000_000}\n")
        self.send_response(204)
        self.end_headers()


ThreadingHTTPServer(("127.0.0.1", int(port)), Fixture).serve_forever()
