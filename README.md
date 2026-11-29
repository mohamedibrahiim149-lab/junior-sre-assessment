Website Health and SSL Certificate Checker
==========================================

What this is
------------
A small PowerShell 7 script that reads URLs from a text file and checks three things for each URL: DNS, HTTP and the SSL certificate. It prints a table, saves a CSV file, and returns an exit code.

What it needs
-------------
- Windows with PowerShell 7 (pwsh). I built and ran it with PowerShell 7.7.0.
- Internet access to the sites in the list.
- Nothing else. No modules, no paid services.

If Windows blocks the script, run this once in the same window:  
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass

How to run
----------
Open pwsh in the project folder and run:

pwsh -File .\health-check.ps1

Then check the exit code:

$LASTEXITCODE

Optional parameters:
```text
-InputFile    the URL list (default: urls.txt next to the script)
-OutputFile   the CSV file (default: output\results.csv)
-TimeoutSec   HTTP and connection timeout (default: 10)
-WarnDays     certificate warning limit (default: 30)
-SlowSeconds  slow response limit (default: 2)
```


Input file
----------
One URL per line. Empty lines and lines starting with # are ignored. Each URL must start with http:// or https://.

Output
------
1. A table in the console: URL, IP, HTTP status, response time, certificate expiry date, days left, status, reason.
2. A CSV file with the same results plus the certificate issuer, whether the certificate is trusted, whether the hostname matches, and the check time (UTC).
3. An exit code:  
   0 = all OK  
   1 = the worst result is WARNING  
   2 = at least one CRITICAL  
   3 = the script could not run (input file missing or empty). This one is my own choice, the task only defines 0, 1 and 2.

How the checks work
-------------------
DNS: [System.Net.Dns]::GetHostAddresses() asks the system for the IP address. I show the first IPv4 address. If DNS fails, the URL is CRITICAL and I skip the other checks, because they cannot work without DNS.

HTTP: one HttpClient sends a GET request. It follows redirects (up to 10) and has a 10 second timeout. A stopwatch measures the time until the response headers arrive. I do not download the page body.

Certificate (HTTPS only): the script opens its own TLS connection with SslStream. The validation callback accepts every certificate, so the script can still read the certificate when it is bad. After that the script decides by itself:
- Expired: the end date is in the past.
- Trusted: the certificate chain has no error (the "expired" chain error is ignored here, because I report expiry separately).
- Hostname: .NET reports a name mismatch or not.  
Days left is counted in whole days. A negative number means the certificate already expired.

Status rules
------------
CRITICAL: DNS does not resolve, no connection or timeout, HTTP 5xx, certificate expired, not trusted, or wrong hostname.  
WARNING: certificate expires in 30 days or less, response slower than 2 seconds, HTTP 4xx, or no HTTPS.  
OK: none of the above.  
If several things are wrong, the worst status wins and the reason lists everything.

Cases the task does not cover (my decisions)
--------------------------------------------
- Final answer is a 3xx redirect that was not resolved: WARNING. The site answers, so it is not down.
- HTTP status below 200: WARNING.
- A line in the input file that is not a valid http or https URL: CRITICAL, so it is never reported as healthy.
- HTTPS site where no certificate could be read although HTTP worked: CRITICAL.
- Input file missing or empty: clear message and exit code 3.
- CSV file cannot be written: a warning is shown, the checks still finish.

Design decisions
----------------
- PowerShell 7 with built-in .NET classes, so nothing has to be installed.
- One function for each job (DNS, HTTP, certificate, status). The status rules are in one function (Get-Verdict) so they are easy to read and change.
- The HTTP check accepts any certificate on purpose. That way a site with a bad certificate still shows its HTTP status, and the certificate problem is reported by the certificate check.
- GET instead of HEAD, because some servers handle HEAD badly.
- URLs are checked one after another. It is simple, but slow for many URLs.
- Every URL runs inside try/catch, so one failing URL cannot stop the script.

Assumptions
-----------
- "Trusted" means trusted by the Windows certificate store of the computer that runs the script.
- "Within 30 days" means 30 days or less. "Slower than 2 seconds" means more than 2000 ms.
- The computer running the script can reach the internet.

Error handling
--------------
- Missing, empty or comment-only input file: red message and exit code 3.
- DNS failure, refused connection, timeout, TLS failure or invalid URL: the URL is marked CRITICAL with a short reason and the script goes on with the next URL.
- Any other unexpected error for one URL is recorded as CRITICAL "Unexpected error". I did not trigger this case in my tests.

Known limitations
-----------------
- No retries. One slow answer can create a WARNING.
- Checks run one by one.
- Only the first (leaf) certificate is checked, not the intermediate ones.
- No revocation check.
- If a URL redirects to another host, the HTTP check follows it, but that host's certificate is not checked.
- The certificate check uses a separate connection from the HTTP check.
- The name of the chain error depends on the system. On my Windows computer a self-signed certificate shows UntrustedRoot.
- IPv6-only sites and proxies were not tested.
- Optional tasks (Dockerfile, Kubernetes CronJob, webhook) are not done.

What I saw with the public test sites
-------------------------------------
These sites are outside my control and they were not always the same.

1. self-signed.badssl.com timed out after 10 seconds in my first two full runs. In later runs it answered normally (HTTP 200, between 0.6 and 1.2 seconds; one run measured 8.3 seconds). Checks I did:
   - curl.exe -v --max-time 15 https://self-signed.badssl.com : connected quickly and stopped with SEC_E_UNTRUSTED_ROOT, which is expected for a self-signed certificate.
   - curl.exe -k -I https://self-signed.badssl.com (also with -A "SanaHealthCheck/1.0") : HTTP/1.1 200 OK.
   - Invoke-WebRequest -SkipCertificateCheck : StatusCode 200.
   - Running my script on this URL alone: HTTP 200 in 1.8 seconds.  
   So the site works and the delay is not constant. I did not find the exact cause. The status is CRITICAL in every case because the certificate is not trusted.

2. wrong.host.badssl.com usually gives "Certificate does not match hostname". In one run the certificate check timed out ("TLS check failed: TCP connect timeout after 10s") while the HTTP check returned 200. The status was CRITICAL both times.

3. expired.badssl.com and wrong.host.badssl.com were sometimes slow (up to about 8 seconds) and sometimes fast (under 1 second).

4. Certificate dates and days left change from day to day, so the numbers in the table below will not be the same on another day.

Sample result (the run in the screenshot)
-----------------------------------------
```text
https://www.microsoft.com       200   OK        All checks passed
https://github.com              200   OK        All checks passed
https://expired.badssl.com      200   CRITICAL  Certificate expired (4248 days ago)
https://wrong.host.badssl.com   200   CRITICAL  Certificate does not match hostname; Certificate expires in 29 days
https://self-signed.badssl.com  200   CRITICAL  Certificate not trusted (UntrustedRoot)
https://nonexistent.invalid     -     CRITICAL  DNS does not resolve
https://httpbin.org/status/503  503   CRITICAL  HTTP 503
https://httpbin.org/status/404  404   WARNING   HTTP 404
https://httpbin.org/delay/5     200   WARNING   Slow response (5134 ms)
http://httpforever.com/         200   WARNING   No HTTPS

Summary: 2 OK, 3 WARNING, 5 CRITICAL. Exit code: 2.
```


Testing
-------
What I ran on my Windows computer with the real list:
- The full list of 10 URLs several times. Checked the table, the CSV file (Import-Csv) and the exit code (2).
- Missing input file: message "Input file not found", exit code 3.
- Empty input file: message "Input file contains no URLs", exit code 3.
- Exit code 1: I ran a file with one OK URL (github.com) and one WARNING URL (httpbin.org/status/404). The summary was 1 OK, 1 WARNING, 0 CRITICAL and the exit code was 1.
- Exit code 0: I ran a file with two OK URLs (microsoft.com and github.com). The summary was 2 OK, 0 WARNING, 0 CRITICAL and the exit code was 0.
- Exit code 2: the full list of 10 URLs has CRITICAL results, so the exit code was 2.
- Manual checks with curl.exe and Invoke-WebRequest for self-signed.badssl.com (see above).

Files
-----
```text
health-check.ps1        the script
urls.txt                the URL list
README.md               this file
RUNBOOK.pdf              the runbook for the 2 AM alert
My_Solution.md          my notes on how I built it
output\results.csv      result of my last run
screenshots\console-output.png   screenshot of the console table
```
