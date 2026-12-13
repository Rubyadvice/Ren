"""Serve only the three local test pages and their generated SVG images."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def artwork(index):
    shapes = ''.join(
        f'<circle cx="{j * 37 % 1660}" cy="{j * 21 % 700}" r="76" '
        f'fill="hsl({(j + index) % 360},75%,55%)"/>'
        for j in range(320)
    )
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="1660" height="700">{shapes}</svg>'


def workload(kind):
    text = '<h3>Typography and motion</h3><p>' + 'Fine detail on a scrolling page. ' * 24 + '</p>'
    style = ('<style>body{margin:auto;width:850px;font:18px/1.6 system-ui}'
             'article{border-bottom:1px solid gray}</style>')
    parts = [style]
    for i in range(450):
        image = f'<img width="830" height="350" loading="lazy" src="/art/{i}">'
        parts.extend(['<article>', text if kind != 'images' else '',
                      image if kind != 'text' else '', '</article>'])
    return ''.join(parts)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.partition('?')[0]
        if path in ('/text', '/images', '/mixed'):
            mime, body = 'text/html', workload(path[1:])
        elif path.startswith('/art/') and path[5:].isdigit() and len(path) < 10:
            mime, body = 'image/svg+xml', artwork(int(path[5:]))
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', mime)
        self.end_headers()
        self.wfile.write(body.encode())


if __name__ == '__main__':
    ThreadingHTTPServer(('127.0.0.1', 49328), Handler).serve_forever()
