# Website Health and SSL Certificate Checker

A PowerShell script that checks DNS, HTTP and the SSL certificate for each URL in a text file.

## What it needs

- Windows with PowerShell 7 (tested with 7.7.0)
- Internet access
- No extra modules
- Only for the optional parts: Docker Desktop (with Kubernetes enabled)

## How to run

Open PowerShell 7 in the project folder:

```powershell
pwsh -File .\health-check.ps1
$LASTEXITCODE
```

If Windows blocks the script, run this first:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

- Input: `urls.txt`, one URL per line. Empty lines and lines starting with `#` are ignored. Use `-InputFile` for another file.
- Output: a console table and `output\results.csv`.
- Exit codes: `0` all OK, `1` worst result is WARNING, `2` at least one CRITICAL, `3` input file missing or empty (my own choice, the task only defines 0, 1 and 2).
- Other parameters: `-TimeoutSec` (10), `-WarnDays` (30), `-SlowSeconds` (2), `-WebhookUrl` (optional, see below).

## Design decisions

- I use built-in .NET classes, so nothing extra has to be installed.
- The certificate is checked on a separate connection. It accepts any certificate so the details can be read, then the script checks expiry, trust and hostname.
- The HTTP check also accepts any certificate, so a site with a bad certificate still shows its HTTP status.
- Response time is measured until the response headers arrive.
- If one URL fails, the script continues with the next one.

My decisions for cases the task does not cover:

- Unresolved 3xx redirect or status below 200: WARNING
- Invalid URL: CRITICAL
- HTTPS works but the certificate cannot be read: CRITICAL
- Missing or empty input file: clear message and exit code 3
- CSV file cannot be written: show a warning and finish the checks

## Assumptions

- "Trusted" means trusted by the computer that runs the script.
- "Within 30 days" means 30 days or less. "Slower than 2 seconds" means more than 2000 ms.

## Optional parts

I did all three optional parts.

Webhook: with `-WebhookUrl <url>` the script sends one JSON message when there is at least one CRITICAL result. The message has the machine name and, for each CRITICAL URL, the URL and the reason. If there is no CRITICAL result nothing is sent. If the webhook fails, the script shows a warning and the exit code does not change. I tested it with webhook.site: with CRITICAL results (message arrived), with only OK results (nothing sent) and with a wrong URL (warning, exit code still 2). The URL is not saved in any file.

```powershell
pwsh -File .\health-check.ps1 -WebhookUrl https://webhook.site/<your-id>
```

Dockerfile: it uses the Microsoft PowerShell image and runs the script on `urls.txt`. The container returns the same exit code as the script (I got 2).

```powershell
docker build -t health-check .
docker run --rm health-check
```

Kubernetes CronJob: `cronjob.yaml` runs the image every 5 minutes (`concurrencyPolicy: Forbid`, `backoffLimit: 0`). I used the Kubernetes cluster (kind) from Docker Desktop. The image is local, so the CronJob uses `imagePullPolicy: Never` and the image must be loaded into the cluster first (see the problems below).

```powershell
kubectl apply -f cronjob.yaml
kubectl create job --from=cronjob/health-check health-check-manual
kubectl logs job/health-check-manual
```

The jobs show as Failed in Kubernetes. That is expected: the script returns 2 when it finds a CRITICAL result, and Kubernetes treats every exit code other than 0 as a failure. A screenshot is in `screenshots\kubernetes-cronjob.png`.

## Known limitations

- No retries, and URLs are checked one at a time.
- Only the server certificate is read for the details. There is no revocation check.
- If a URL redirects to another host, that host's certificate is not checked.
- IPv6-only sites and proxies were not tested.
- In the container, the CSV file is written inside the container and is lost when it stops. I did not add a volume or storage.
- The CronJob needs the image loaded into the cluster by hand. A real setup would use a registry.
- The CronJob only runs the check and the log shows the table. It does not store the results.

## What I saw with the test sites

- `self-signed.badssl.com` timed out in my first two full runs and answered later. `curl.exe -k -I` and `Invoke-WebRequest -SkipCertificateCheck` returned 200. `curl.exe -v` without `-k` reported an untrusted root. I did not find the cause of the delay.
- In one run, the certificate check for `wrong.host.badssl.com` timed out while HTTP returned 200. It was still CRITICAL. In other runs it usually showed a hostname mismatch.
- `expired.badssl.com` and `wrong.host.badssl.com` were sometimes slow (up to about 8 seconds), and sometimes the certificate check timed out. The results in the container and in Kubernetes were the same as on Windows (2 OK, 3 WARNING, 5 CRITICAL).

## Problems I ran into

- Docker was not installed, and `wsl --version` only printed the help text, so WSL was too old for Docker Desktop. `wsl --update` printed the same help text. `wsl --install --no-distribution` installed a new WSL, and after a restart `wsl --version` worked and Docker Desktop started.
- The CronJob pod stayed in `ErrImageNeverPull`. `docker images` showed the image, but the kind node has its own image store and did not have it. I saved the image with `docker save`, copied it into the node with `docker cp` and imported it with `ctr -n k8s.io images import`. After that the pod ran.
- PowerShell 7.7 warned that `-NoTypeInformation` is obsolete, so I removed it. VS Code warned that `$sender` is a built-in variable, so I renamed it in the certificate callback.
