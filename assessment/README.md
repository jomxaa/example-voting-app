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
| Final commit on `assessment-ci` | `<FILL IN: git rev-parse HEAD>` |
| Passing run | `<FILL IN: link to the green Actions run>` |
| Runner image | `<FILL IN from the "Record tested commit and tool versions" step>` |
| Docker client / server | `<FILL IN from the same step>` |
| actionlint (local lint of the workflow) | 1.7.7, no findings |

## Troubleshooting notes

`<FILL IN: what failed during development, if anything, and whether it came
from the application, the Docker configuration, container startup, or the CI
check itself, plus what was changed.>`

One deliberate check: a temporary commit that broke the app (for example an
invalid gunicorn command) turned the check red with the container logs shown,
and was then reverted. `<FILL IN: link to that red run>`
