# Kubernetes

The YAML files in `kube/` are the single description of how agent-airlock runs. The same files are used in two
places:

- **On your machine:** `podman kube play` (see [Podman](podman.md)).
- **In a cluster:** `kubectl apply`.

There is no Compose file and no Quadlet file for the product itself, so what you try locally is what you deploy.

## The files

| File | What it is |
|---|---|
| `omp-model-proxy.yaml` | The model-proxy, with its ConfigMap, Deployment and Service. |
| `omp-egress.yaml` | The egress proxy and its allowlist. |
| `omp-otel-collector.yaml` | The telemetry collector. |
| `omp-ollama.yaml` | Ollama, for a cluster. With Podman, Ollama is a plain container instead. |
| `omp-agent.yaml` | The agent as a pod, with volume claims for its settings and project. |
| `omp-job-hello.yaml` | A one-shot "hello world" job: omp runs once with nobody at the keyboard. |
| `network-policy.yaml` | Who may talk to whom, for a cluster (see below). |

Each file starts with a comment that says what it does, how to start and stop it, and how to change it. What each
piece does is on [The stack](../containers/stack.md).

## Podman and a cluster differ

`podman kube play` is not a full cluster, and it skips some fields:

| Field | With Podman | In a cluster |
|---|---|---|
| `NetworkPolicy` | Ignored. The same rules come from the Podman networks: the agent is only on `omp-internal`, which has no route out. | Enforced, if the network plugin supports it. |
| `emptyDir.sizeLimit` | Ignored, so a pod is limited only by your machine's memory. | Enforced. |
| `stdin: true` | The manifest comment says it is ignored. Use `scripts/omp.sh` for interactive work. | `kubectl attach --stdin --tty omp-agent` types into omp. |

!!! note
    In one test, `podman attach omp-agent-omp-agent` did accept typing on a pod started with `podman kube play`,
    which the manifest comment says should not work. The reason is not understood yet, so don't rely on it.

## The hello job

The job copies a sample project into an empty folder, asks omp one question about it, writes the answer to the
`omp-job-results` volume and stops. It asks omp to start a sub-agent, so it also proves that sub-agents work and keep
their sessions in memory.

From the repository root, after `bash scripts/setup.sh`:

```sh
podman kube play kube/omp-job-hello.yaml --network omp-internal
podman wait omp-job-hello-pod-omp-agent     # prints the exit code; 0 means it worked
podman run --rm --volume omp-job-results:/results:ro --entrypoint cat \
  localhost/agent-airlock /results/hello-result.md
podman kube down kube/omp-job-hello.yaml    # removes the job; the answer is kept
```

### Why the job loosens approvals

The starter setting is `tools.approvalMode: always-ask`, so omp asks before it acts. A job has nobody to answer, so
omp would refuse to start a sub-agent. The job's command therefore runs omp with `--approval-mode yolo`, which lifts
the question **for that one run only**. It is not saved, and the agent's own settings still ask. It is safe here
because the job has no credentials, no internet route, a read-only image and a sample project that is thrown away.

### Why the job waits for its sub-agent

A sub-agent runs in the background. In one-shot mode (`-p`), omp normally stops as soon as the main agent has replied,
which kills the sub-agent before it has read anything. The answer is then made up, and the job still exits with code 0.
The job's command therefore also passes `--wait-async`, so omp waits for the sub-agent to finish first.

## Trying it on a local cluster

!!! note
    These steps were run on a one-node [k3s](https://k3s.io/) cluster (Kubernetes 1.35, on a CPU with no GPU) with
    every file applied, the network-policy test below passing, and the hello job answering correctly. Only k3s was
    tried: on another cluster, check the image import and the storage class first.

The images are local (`localhost/...` with `imagePullPolicy: Never`), and a cluster has its own image store, so
each image must be copied in first. With [k3s](https://k3s.io/):

```sh
for image in localhost/agent-airlock:latest localhost/agent-airlock-egress:latest \
             localhost/omp-model-proxy:latest localhost/omp-otel-collector:latest \
             docker.io/ollama/ollama:0.40.19; do
  podman save "$image" | sudo k3s ctr images import -
done
```

If you build an image again, import it again, and then delete the pod that uses it so it starts from the new image
(`kubectl delete pod omp-agent`, then apply `omp-agent.yaml` again). A running pod keeps the image it started with.

Then apply the files. Use a namespace so one command removes everything later:

```sh
kubectl create namespace omp
kubectl config set-context --current --namespace=omp
kubectl apply --filename kube/omp-otel-collector.yaml
kubectl apply --filename kube/omp-egress.yaml
kubectl apply --filename kube/omp-ollama.yaml
kubectl apply --filename kube/omp-model-proxy.yaml
kubectl apply --filename kube/network-policy.yaml
kubectl apply --filename kube/omp-agent.yaml
kubectl wait --for=condition=Available deployment --all --timeout=120s
```

The cluster can't download models for Ollama (the policy gives it no way out), so copy them in from a Podman Ollama:

```sh
podman exec omp-ollama tar -C /root/.ollama -cf - models \
  | kubectl exec -i deploy/omp-ollama -- tar -C /home/ollama-data -xf -
kubectl exec deploy/omp-ollama -- ollama list
```

This copies every model your Podman Ollama holds, so it can be several gigabytes. The last line should list them.
Do this before the hello job below, because the job needs the model.

To check the network policy, start a pod that carries the agent's label. It tries two things: the internet, which
must fail, and the model-proxy, which must work. The second one proves the test itself is not broken:

```sh
kubectl run nettest --rm -it --image=localhost/agent-airlock --image-pull-policy=Never \
  --labels=app.kubernetes.io/name=omp-agent --command -- bun --eval '
const t = async (url) => {
  try { return (await fetch(url, { signal: AbortSignal.timeout(5000) })).status; }
  catch { return "blocked"; }
};
console.log("internet:", await t("https://example.com"));
console.log("model-proxy:", await t("http://omp-model-proxy:8080/"));
'
```

You should see `internet: blocked` and `model-proxy:` followed by a number (any HTTP status means the door is open).
If the internet line shows a number, the policy is not enforced. If the model-proxy line says `blocked`, something
else is wrong, such as a missing proxy or policy, so the first line proves nothing. (The agent image has no `curl`,
which is why the test uses `bun`.)

### Run the hello job

```sh
kubectl apply --filename kube/omp-job-hello.yaml
kubectl wait --for=condition=complete job/omp-job-hello --timeout=900s
```

The job writes its answer to the `omp-job-results` claim, not to its log, so the log only shows "Working...".
To read the answer, start a small pod that mounts the claim:

```sh
kubectl run peek --rm -i --restart=Never --image=localhost/agent-airlock --image-pull-policy=Never \
  --overrides='{"spec":{"volumes":[{"name":"r","persistentVolumeClaim":{"claimName":"omp-job-results"}}],"containers":[{"name":"peek","image":"localhost/agent-airlock","imagePullPolicy":"Never","command":["cat","/r/hello-result.md"],"volumeMounts":[{"name":"r","mountPath":"/r","readOnly":true}]}]}}'
```

The answer should say the repository is a small sample project that holds only a README. A job's settings can't be
changed once it exists, so to run it again, first delete it: `kubectl delete job omp-job-hello`.

### What to expect

- **Time.** The first answer after Ollama starts took about 3 minutes on a machine with no GPU, because Ollama has
  to load the model. Later runs took about 30 seconds while the model was still loaded. `OLLAMA_KEEP_ALIVE` in
  `omp-ollama.yaml` keeps it loaded for 30 minutes. A bigger model such as `qwen2.5:7b` fits in the 8Gi memory limit
  but needed from 3 to 19 minutes for the same job.
- **A refused domain in the egress log.** omp tries to download a public model catalog from `catalog.stencil.so`. The
  egress proxy refuses it and omp uses the copy it ships with, so this is expected and harmless.
- **Status 499 in the model-proxy log.** The caller hung up before the reply, for example when omp exits. A real
  failure of the model server shows as 502.
- **A confident but wrong answer is a warning sign.** If a sub-agent cannot reach a model, the main agent may still
  answer, and the job still exits 0. The settings `PI_SMOL_MODEL` and `PI_SLOW_MODEL` and the `--wait-async` flag
  exist to prevent this. A small model such as `qwen2.5:3b` can still give a wordy answer.

!!! warning
    `kubectl delete --filename` on `omp-agent.yaml` or `omp-ollama.yaml` also deletes their volume claims and the data
    in them. `kubectl delete namespace omp` removes everything.
