# Website Health and SSL Certificate Checker

A PowerShell script that checks DNS, HTTP and the SSL certificate for each URL in a text file.

## What it needs

- Windows with PowerShell 7 (tested with 7.7.0)
- Internet access
- No extra modules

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
- Exit codes: `0` all OK, `1` worst result is WARNING, `2` at least one CRITICAL.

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

## Known limitations

- No retries, and URLs are checked one at a time.
- Only the server certificate is read for the details. There is no revocation check.
- If a URL redirects to another host, that host's certificate is not checked.
- IPv6-only sites and proxies were not tested.
- The optional tasks were not done.

## What I saw with the test sites

- `self-signed.badssl.com` timed out in my first two full runs and answered later. `curl.exe -k -I` and `Invoke-WebRequest -SkipCertificateCheck` returned 200. `curl.exe -v` without `-k` reported an untrusted root. I did not find the cause of the delay.
- In one run, the certificate check for `wrong.host.badssl.com` timed out while HTTP returned 200. It was still CRITICAL. In other runs it usually showed a hostname mismatch.
- `expired.badssl.com` and `wrong.host.badssl.com` were sometimes slow (up to about 8 seconds).
