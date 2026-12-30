# PRD: replace the collector's batch processor

Status: option B chosen and applied on 2026-12-30. Per-agent collectors with labels: checked, not built.

## Summary

The telemetry collector used the OpenTelemetry `batch` processor, which is deprecated. We remove it and group in
the exporter instead (option B). Later, each agent gets its own collector, which labels what it forwards to a
central collector.

## Problem

- The `batch` processor is [marked deprecated][readme] for traces, metrics and logs, dated 2026-11-24. With
  collector 0.167.0 it logs deprecation warnings at start-up.
- I found no date for its removal. The [deprecation issue][issue] gave none.
- Once it is removed, the next upgrade would fail to build (the part was listed in `builder-config.yaml`).

## Setup before the change

- `kube/omp-otel-collector.yaml`: `batch: {}` under `processors`, last in the traces and metrics pipelines, after
  `memory_limiter`, `filter`, `transform` and `redaction`.
- The only exporter is `debug`, which writes to the collector's own log. Nothing leaves the machine.
- The config comment gave the purpose: fewer, larger log entries.

## Goals

1. No deprecated component in the collector, and no deprecation warnings at start-up.
2. No change to what the collector removes: only allowlisted fields reach the log.
3. Allowlisted telemetry still arrives, including what omp sends as it exits.
4. Telemetry stays grouped.

## Non-goals

- Changing the allowlist.
- Building the per-agent collectors or the central collector (see "Next").
- Upgrading the collector to another version.

## Options

| Option                               | What changes                                                      | For                                                                | Against                                                                        |
| ------------------------------------ | ----------------------------------------------------------------- | ------------------------------------------------------------------ | ------------------------------------------------------------------------------ |
| A. Remove it                         | Drop the processor from the config, both pipelines and the build. | Least code and config. No queue.                                   | No grouping, and entries were lost in a burst.                                 |
| **B. Batch in the exporter** (chosen) | As A, plus `sending_queue: {batch: {}}` on `debug`.              | Keeps grouping. This is what upstream suggests for most pipelines. | Adds a queue in memory, so data can be lost if the collector is killed.        |
| C. `queue_batch` processor           | Replace the part with `queue_batch`.                              | Keeps batching inside the pipeline.                                | A new part to add to the build. Upstream suggests it for cases we do not have. |
| D. Do nothing                        | Nothing.                                                          | No work now.                                                       | Fails at a later upgrade.                                                      |

**Why B:** grouped entries are wanted, also because a central collector may be added. Grouping also matters for
completeness: without it, a burst of 30 spans left only 10 in the log (see "What has been tested"). The likely
cause is that the collector's own logger drops repeated entries. That is not confirmed.

## Requirements

1. `kube/omp-otel-collector.yaml`: remove `batch: {}` and `batch` from both pipelines, and add
   `sending_queue: {batch: {}}` to the `debug` exporter.
2. `otel-collector/builder-config.yaml`: remove the `batchprocessor` line and its mention in the comment.
3. `scripts/smoke-test.sh`: update the two comments that explain the waiting. Keep the waiting loops.

## Acceptance criteria

- The collector image builds.
- Its start-up log has no deprecation warnings and no errors.
- The full smoke test passes with the rebuilt image. `setup.sh` skips images that exist, so build it first with
  `make otel-build` and remove the old pods with `make down`.
- The smoke test's telemetry check still shows the marker text absent and the allowlisted token count present.
- The image scan passes.

## Risks

| Risk                                   | Handling                                                                   |
| -------------------------------------- | -------------------------------------------------------------------------- |
| A field gets past the allowlist.       | The processors that remove fields do not change. The smoke test checks it. |
| Telemetry in the queue is lost.        | Accepted: the queue holds data for a fraction of a second.                 |
| A smoke check relied on the old delay. | Run the full smoke test, not only the telemetry checks.                    |

## Rollback

Revert the commit, then run `make down`, `make otel-build` and `make setup`.

## Next: one collector per agent, with a label

Each agent is to have its own collector. A central collector then groups telemetry by a label.

What the check showed (two "agent" collectors and one "central" collector, on copies of the config):

- A second `transform` step, placed after `redaction`, can set the resource attribute `airlock.agent.id` from an
  environment variable. No new processor type is needed.
- The collector's value replaced a forged one sent by the agent.
- The central collector received `agent-a` and `agent-b` with their own telemetry.

```yaml
processors:
  transform/label:
    error_mode: propagate
    trace_statements:
      - set(resource.attributes["airlock.agent.id"], "${env:AGENT_LABEL}")
    metric_statements:
      - set(resource.attributes["airlock.agent.id"], "${env:AGENT_LABEL}")
```

Still to do before building it:

- **Exporter:** add `otlp_http` to `builder-config.yaml` (`otlphttp` is a deprecated alias), with its own
  `sending_queue: {batch: {}}`.
- **Network:** the collector is only on `omp-internal`, which has no way out. Reaching a central collector needs a
  route, with TLS and authentication. This changes the isolation and needs its own review.
- **Pods:** today one collector serves the stack. One per agent needs a naming scheme for pods, the label value and
  `OTEL_EXPORTER_OTLP_ENDPOINT`.
- **Central collector:** if it filters with an allowlist, it must allow `airlock.agent.id`.
- **Logs:** there is no `logs` pipeline, on purpose. The label applies to traces and metrics only.

## What has been tested

On 2026-12-30, collector 0.167.0, with 30 spans sent at once:

| Config      | Log entries | Spans in the log | Deprecation warnings |
| ----------- | ----------- | ---------------- | -------------------- |
| B (applied) | 1           | 30               | 0                    |
| A           | 10          | 10               | 0                    |

The per-agent label was checked as described above, with a trial image that had the extra exporter.

Not tested: the label with real omp telemetry, TLS or authentication, and a central collector on another machine.

## Open questions

- What should the label hold: the agent's name, the project, the user or a generated ID?
- Where will the central collector run, and who operates it?

[readme]: https://github.com/open-telemetry/opentelemetry-collector/blob/v0.167.0/processor/batchprocessor/README.md
[issue]: https://github.com/open-telemetry/opentelemetry-collector/issues/12022
