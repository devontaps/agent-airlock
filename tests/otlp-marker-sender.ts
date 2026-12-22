// otlp-marker-sender.ts: sends test telemetry with a forbidden field to the collector.
//
// What it is for: smoke-test check #23 proves that the telemetry collector keeps
// only allowlisted fields, whoever sends the data. This program plays "some other
// program in the agent's container": it puts the forbidden attribute
// gen_ai.tool.call.result, holding a marker text, at every level OpenTelemetry
// has (resource, scope, span, span event, span link, metric data point and
// exemplar), in a span's status message and in a log record's body. It also
// sends one allowlisted token count, gen_ai.usage.input_tokens = 42, which must
// get through. The check then searches the collector's log for the marker.
//
// How to run it: the smoke test runs it inside an agent container with
//   bun /tests/otlp-marker-sender.ts
// It reads the collector's address from OTEL_EXPORTER_OTLP_ENDPOINT, which the
// agent's flags already set (http://omp-otel-collector:4318). It needs no
// packages: it uses Bun's built-in fetch and sends OTLP as JSON.
//
// Exit code: 0 when the collector accepted both the traces and the metrics,
// 1 otherwise. The logs request may be refused (the collector has no logs
// pipeline), and that is fine: only the marker's absence from the log matters.

// Why: one marker text, searched for in the collector's log by the check.
const MARKER = "OMP_SMOKE_MARKER_8461";

// Why: the collector's address, from the same variable omp itself uses.
const endpoint = process.env.OTEL_EXPORTER_OTLP_ENDPOINT;
if (!endpoint) {
  console.error(
    "agent-airlock: OTEL_EXPORTER_OTLP_ENDPOINT is not set, so the test sender does not know where the collector is. Run it through the smoke test, which sets the agent's environment.",
  );
  process.exit(1);
}

// Why: OTLP JSON wants times as nanoseconds since 1970, written as text.
const nowNanos = `${Date.now()}000000`;

// Why: the forbidden attribute, written the way OTLP JSON writes attributes.
// It is reused at every level below.
const forbidden = { key: "gen_ai.tool.call.result", value: { stringValue: MARKER } };

// Why: the resource (who sent it) and scope (which library sent it), shared by
// the traces, metrics and logs below. service.name is allowlisted; the
// forbidden attribute sits next to it at both levels.
const resource = {
  attributes: [{ key: "service.name", value: { stringValue: "omp-smoke-sender" } }, forbidden],
};
const scope = { name: "omp-smoke-sender", attributes: [forbidden] };

// Why: one span with the forbidden attribute on itself, on a span event and on
// a span link, the marker in its status message, and the allowlisted token count.
// Trace and span IDs are fixed hex text; any valid value would do.
const traces = {
  resourceSpans: [
    {
      resource,
      scopeSpans: [
        {
          scope,
          spans: [
            {
              traceId: "5b8efff798038103d269b633813fc60c",
              spanId: "eee19b7ec3c1b174",
              name: "omp-smoke-span",
              kind: 1,
              startTimeUnixNano: nowNanos,
              endTimeUnixNano: nowNanos,
              attributes: [forbidden, { key: "gen_ai.usage.input_tokens", value: { intValue: "42" } }],
              events: [{ timeUnixNano: nowNanos, name: "omp-smoke-event", attributes: [forbidden] }],
              links: [
                {
                  traceId: "5b8efff798038103d269b633813fc60d",
                  spanId: "eee19b7ec3c1b175",
                  attributes: [forbidden],
                },
              ],
              status: { code: 2, message: MARKER },
            },
          ],
        },
      ],
    },
  ],
};

// Why: one counter metric whose data point, and the data point's exemplar (a
// sample value), both carry the forbidden attribute. The check also looks for
// the metric's name, to know the metrics have been written.
const metrics = {
  resourceMetrics: [
    {
      resource,
      scopeMetrics: [
        {
          scope,
          metrics: [
            {
              name: "omp.smoke.marker.metric",
              sum: {
                aggregationTemporality: 2,
                isMonotonic: true,
                dataPoints: [
                  {
                    asInt: "1",
                    timeUnixNano: nowNanos,
                    attributes: [forbidden],
                    exemplars: [{ asInt: "1", timeUnixNano: nowNanos, filteredAttributes: [forbidden] }],
                  },
                ],
              },
            },
          ],
        },
      ],
    },
  ],
};

// Why: one log record with the marker in its body (free text) and as an
// attribute. The collector has no logs pipeline, so none of it may appear.
const logs = {
  resourceLogs: [
    {
      resource,
      scopeLogs: [
        {
          scope,
          logRecords: [{ timeUnixNano: nowNanos, body: { stringValue: MARKER }, attributes: [forbidden] }],
        },
      ],
    },
  ],
};

// Why: send one body to one OTLP path and report the HTTP status, so the check
// can show what happened. A network error counts as status 0. Each request
// gives up after 10 seconds, so a missing collector never hangs the check.
async function send(path: string, body: unknown): Promise<number> {
  try {
    const response = await fetch(`${endpoint}${path}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(10000),
    });
    console.log(`${path}: status ${response.status}`);
    return response.status;
  } catch (error) {
    console.log(`${path}: not sent (${(error as Error).message})`);
    return 0;
  }
}

// Why: send all three. Traces and metrics must be accepted (a 2xx status), or
// the check would prove nothing. The logs result is only printed.
const tracesStatus = await send("/v1/traces", traces);
const metricsStatus = await send("/v1/metrics", metrics);
await send("/v1/logs", logs);

// Why: say plainly what went wrong and what to look at next.
const accepted = (status: number) => status >= 200 && status < 300;
if (!accepted(tracesStatus) || !accepted(metricsStatus)) {
  console.error(
    "agent-airlock: the collector did not accept the test traces and metrics. Check that it is running with 'podman logs omp-otel-collector-pod-omp-otel-collector'.",
  );
  process.exit(1);
}
