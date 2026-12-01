# Website Health and SSL Certificate Checker

A PowerShell script that checks DNS, HTTP and the SSL certificate for each URL in a text file.

## What it needs

- Windows with PowerShell 7. I tested it with 7.7.0
- Internet access
- No extra modules
- Docker Desktop with Kubernetes, only for the Docker and CronJob parts

## How to run

Open PowerShell 7 in the project folder:

```powershell
pwsh -File .\health-check.ps1
$LASTEXITCODE
```

If Windows blocks the downloaded script, run this first:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

- Input: `urls.txt`, one URL per line. Empty lines and lines starting with `#` are ignored.
- Output: a console table and `output\results.csv`. The CSV also has the certificate issuer, trust and hostname result.
- Exit codes: `0` all OK, `1` worst result is WARNING, `2` at least one CRITICAL, `3` input file missing or empty.
- Optional parameters: `-InputFile`, `-OutputFile`, `-TimeoutSec`, `-WarnDays`, `-SlowSeconds`, `-WebhookUrl`.

## Design decisions

- I use built-in .NET classes, so no modules are needed.
- The certificate is read on a separate connection. It accepts any certificate so the details can be read, then the script checks expiry, trust and hostname.
- The HTTP check also accepts any certificate, so a site with a bad certificate can still show its HTTP status. The certificate check decides if it is CRITICAL.
- Response time is measured until the response headers arrive.
- URLs are checked one at a time to keep the script simple. If one fails, the script continues with the next.

For cases the task does not cover:

- A redirect that is not resolved, or a status below 200, is WARNING.
- An invalid URL is CRITICAL.
- HTTPS that works while the certificate cannot be read is CRITICAL.
- A missing or empty input file shows a message and returns `3`.
- If the CSV cannot be written, the script shows a warning and continues.

## Assumptions

- "Trusted" means trusted by the computer that runs the script.
- "Within 30 days" means 30 days or less. "Slower than 2 seconds" means more than 2000 ms.

## Optional parts

### Webhook

With `-WebhookUrl` the script sends one JSON message if there is at least one CRITICAL result. It has the machine name, and each CRITICAL URL with its reason. If sending fails, the script shows a warning and the exit code stays the same.

```powershell
pwsh -File .\health-check.ps1 -WebhookUrl "https://webhook.site/your-id"
```

### Docker

The image uses the Microsoft PowerShell image and runs the script on `urls.txt`.

```powershell
docker build -t health-check .
docker run --rm health-check
```

### Kubernetes CronJob

`cronjob.yaml` runs the image every 5 minutes. It does not start a new run while one is active, and does not retry a failed job. I used the kind cluster in Docker Desktop. The image is local, so first build it and load it into the node:

```powershell
docker save health-check:latest -o health-check.tar
docker cp health-check.tar desktop-control-plane:/health-check.tar
docker exec desktop-control-plane ctr -n k8s.io images import /health-check.tar
```

Then create the CronJob and run it once:

```powershell
kubectl apply -f cronjob.yaml
kubectl create job --from=cronjob/health-check health-check-manual
kubectl logs job/health-check-manual
```

A job shows as Failed when the script returns a code other than 0. This is expected with the test list. A screenshot is in `screenshots\kubernetes-cronjob.png`.

## Known limitations

- No retries, and URLs are checked one at a time.
- There is no certificate revocation check.
- If a URL redirects to another host, that host's certificate is not read separately.
- IPv6-only sites and proxies were not tested.
- The container's CSV file is lost when the container is removed.
- The CronJob does not pass `-WebhookUrl`, so it sends no notification.
- The CronJob needs the image loaded by hand. A real setup would use a registry.

## What I saw with the test sites

The `badssl.com` results changed between runs:

- `self-signed.badssl.com` sometimes timed out after 10 seconds, and in other runs showed an untrusted certificate. After an early timeout, `curl.exe -k -I` and `Invoke-WebRequest -SkipCertificateCheck` returned 200, and `curl.exe -v` reported an untrusted root.
- `expired.badssl.com` and `wrong.host.badssl.com` sometimes had a timeout on the HTTP request or the certificate connection. When the certificate was read, they showed expired or hostname mismatch.

I did not find the cause of the delays. I compared several runs on Windows, in Docker and in Kubernetes. These sites stayed CRITICAL in the runs I compared.
