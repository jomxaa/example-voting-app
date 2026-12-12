# Vote image smoke test (pull-request CI)

Workflow: [`.github/workflows/vote-smoke-test.yml`](../.github/workflows/vote-smoke-test.yml)

## What the check verifies

On every pull request (opened, synchronize, reopened) a single job on a
GitHub-hosted `ubuntu-24.04` runner:

1. Checks out the code proposed by the PR.
2. Builds `./vote/Dockerfile` with `./vote` as build context. No `--target` is
   passed, so Docker builds the default (last) stage, `final`, i.e. the real
   production image with gunicorn on port 80.
3. Starts a container from that freshly built image, publishing container
   port 80 on `127.0.0.1:8080`.
4. Polls `GET /` every 2 seconds for up to 60 seconds. It passes only on an
   exact **HTTP 200**. Connection errors (code `000`), any other status, or the
   container exiting all count as failure, and the loop stops early if the
   container is no longer running.
5. On failure, prints `docker ps`, the container exit code and the container
   logs. The test container is always removed at the end.

**Green** means: the vote image builds, starts and serves its home page.
**Red** means one of those three things did not happen; the failed step name and
the "Show container status and logs" step tell you which.

Safety: `permissions: contents: read` only, `persist-credentials: false` on
checkout, `pull_request` trigger (not `pull_request_target`), no secrets, no
registry login, the image is never pushed, nothing is deployed.

## How to rerun it

- Push a new commit to the PR branch (triggers `synchronize`), or
- Open the PR's **Checks** tab, select the run and click **Re-run jobs**, or
- Locally, with Docker installed, from the repository root:

  ```bash
  docker build -f ./vote/Dockerfile -t vote-smoke:local ./vote
  docker run -d --name vote-smoke -p 127.0.0.1:8080:80 vote-smoke:local
  for i in $(seq 1 30); do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://127.0.0.1:8080/ || true)
    echo "attempt $i -> $code"; [ "$code" = 200 ] && break; sleep 2
  done
  docker logs vote-smoke; docker rm -f vote-smoke
  ```

## Limitation

The check only proves the vote container starts and renders `/` with a GET.
It does not exercise Redis or the rest of the stack: a POST vote (which needs
Redis) could still be broken while this check is green. Also,
`vote/requirements.txt` is unpinned, so a new upstream release of Flask,
Redis or gunicorn can change the result without any change in the PR.

## Tested commit and tool versions

| Item | Value |
|---|---|
| Baseline commit | `63e9150ca17af4ed05880d4245e486481f73fcb4` |
| Final commit on `assessment-ci` | head of [PR #1](https://github.com/jomxaa/example-voting-app/pull/1); its latest check is the final result |
| First passing run | [run 48987145202](https://github.com/jomxaa/example-voting-app/actions/runs/48987145202) on head `71d9e4f` (merge ref `691e389`) |
| Deliberate failing run | [run 48987269999](https://github.com/jomxaa/example-voting-app/actions/runs/48987269999) on head `6f8461f` |
| Runner image | GitHub-hosted `ubuntu-24.04`, image version 20261129.29.1 |
| Docker client / server | 28.0.4 / 28.0.4 (buildx v0.39.1) |
| curl | 8.5.0 |
| actionlint (local lint of the workflow) | 1.7.7, no findings |

## Troubleshooting notes

**First green run.** Attempt 1 got `HTTP 000` (connection refused: gunicorn
was not listening yet) and attempt 2 got `HTTP 200`. This is why the check
retries instead of sending a single request right after `docker run`.

**Deliberate red run (application startup failure).** Commit `6f8461f`
temporarily changed the `CMD` in `vote/Dockerfile` to
`gunicorn app:does_not_exist`. The image still **built successfully**, which
shows why a build alone is not enough. The container then exited with code 1,
the check stopped at once with `Container is 'exited' (not running)` instead of
waiting for the full timeout, and the failure step printed the cause from the
container logs: `Failed to find attribute 'does_not_exist' in 'app'` and
`HaltServer 'App failed to load.'`. That commit was reverted in the next
commit, so no application change remains in the PR.

**Unrelated red check from an existing upstream workflow.** While the
temporary commit touched `vote/**`, the repository's existing `Build Vote`
workflow (`call-docker-build-vote.yaml`, inherited from upstream) also ran and
failed with `Username and password required`. It calls a reusable
build-and-push workflow that logs in to Docker Hub with secrets this fork does
not have. It is not part of this check and only triggers when a PR changes
`vote/**`; the final PR diff does not, so it does not run. I left it unchanged
because editing it is outside the scope of this assessment.

No change to the application or the Dockerfile was needed for the check to
pass.
