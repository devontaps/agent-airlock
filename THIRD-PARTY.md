# Third-party software

This repository holds only our own files. The programs below are downloaded when you build or run the images. They
keep their own licenses. Licenses are listed from each project's own pages; check them again before you rely on them.

| Component | License | How it is used |
|---|---|---|
| omp (`@oh-my-pi/pi-coding-agent`) | MIT | Installed from npm into the agent image |
| Bun | MIT | Runs omp inside the agent image |
| Debian 13 slim | Mixed (mostly GPL, LGPL, MIT, BSD) | Base of the agent and egress images |
| ripgrep | MIT or Unlicense | Search tool inside the agent image |
| git | GPL-2.0 | Tool inside the agent image |
| Chromium (optional image) | BSD-3-Clause and others | Only in the `with-browser` image |
| tinyproxy | GPL-2.0 | The egress proxy image |
| OpenTelemetry Collector and contrib parts | Apache-2.0 | Compiled into the telemetry collector image |
| Go | BSD-3-Clause | Builds the model-proxy and the collector |
| Ollama | MIT | The local model server (run separately) |

> [!NOTE]
> If you publish a built image, that image contains GPL programs (git, tinyproxy and parts of Debian). You must then
> offer their source code. Publishing only this repository does not have that duty.
