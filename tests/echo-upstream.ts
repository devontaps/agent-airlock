// echo-upstream.ts: a tiny stand-in for a model server, used by smoke-test check #13.
//
// What it is for: check #13 proves that the model-proxy removes the agent's
// credentials before it forwards a request. To see what the proxy really sent,
// the check points a throwaway proxy at this server. It answers every request
// with a JSON text holding the method, the path and every header it received,
// so the check can look for credentials in it.
//
// How to run it: the smoke test runs it inside the agent image, on the
// omp-outside network, with
//   bun /tests/echo-upstream.ts
// It listens on port 9000 (or the PORT variable). It needs no packages: it uses
// Bun's built-in web server.

// Why: one default port, shared with the smoke test, which writes the same
// number into the throwaway proxy's upstream address.
const port = Number(process.env.PORT ?? 9000);

Bun.serve({
  port,
  // Why: reply with what arrived. The body is read and thrown away, never
  // echoed, so the reply can only show headers.
  async fetch(request) {
    await request.arrayBuffer();
    const headers: Record<string, string> = {};
    request.headers.forEach((value, name) => {
      headers[name] = value;
    });
    return Response.json({
      method: request.method,
      path: new URL(request.url).pathname,
      headers,
    });
  },
});

console.log(`agent-airlock: the echo upstream is listening on port ${port}.`);
