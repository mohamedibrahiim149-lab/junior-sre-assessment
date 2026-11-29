My Solution: how I built the health checker
===========================================

These are my notes. I built the script step by step in VS Code on Windows with PowerShell 7.7.0. After every part I ran it and checked the result before I started the next part.

The task in my own words
------------------------
Read a list of URLs. For every URL check DNS, HTTP (status and time) and the SSL certificate. Give each URL a status (OK, WARNING or CRITICAL) with a short reason. Show a table, save a CSV file and return an exit code. One bad URL must never stop the script. A missing or empty input file must give a clear message.

Why PowerShell 7
----------------
The task prefers it. It can use .NET classes directly (Dns, HttpClient, SslStream), so I need no extra tools. Every result is an object, so the table, the CSV and the exit code come from the same data. The script starts with #Requires -Version 7.0, so the old Windows PowerShell refuses to run it.

Structure of the script
-----------------------
Parameters at the top, then one function for each job, then the main part at the bottom.

```text
Read-UrlList           reads the file, removes spaces, skips empty lines and # lines
Test-Dns               finds the IP address
Test-IsTimeout         checks if an error is a timeout
Get-RootMessage        finds the real error message inside wrapped errors
New-CheckerHttpClient  creates the HttpClient (10 s timeout, follows redirects)
Test-Http              sends the request, measures the time, returns status or error
Get-CertificateInfo    opens a TLS connection and reads the certificate
Get-Verdict            applies the status rules
Invoke-UrlCheck        runs all checks for one URL and returns one result row
Get-ExitCodeForResults returns 0, 1 or 2
Main part              checks the input file, loops over the URLs, prints the table, writes the CSV, sets the exit code
```

Part by part
------------

Part 1: folder and input file  
What: created the project folder, output and screenshots folders, and urls.txt with the 10 URLs from the task.  
Why: the script needs an input file and a place for the results.  
Check: Get-ChildItem and Get-Content .\urls.txt.

Part 2: parameters and reading the file  
What: the param block and Read-UrlList. Then the checks for a missing file and an empty file.  
Why: the task asks for a clear message instead of a crash.  
How: Test-Path checks the file. Get-Content reads it. Where-Object removes empty lines and lines starting with #. If something is wrong, Write-Host shows a red message and exit 3 stops the script.  
Check: I ran it with a missing file and with an empty file. Both gave the message and exit code 3 ($LASTEXITCODE).  
What can go wrong: the execution policy can block scripts. $PSScriptRoot is empty if the code is pasted in the terminal instead of run as a file.

Part 3: DNS  
What: Test-Dns.  
Why: if the name does not resolve, nothing else works. That is CRITICAL.  
How: [System.Net.Dns]::GetHostAddresses() inside try/catch. It returns Resolved true or false and the IP. I show the first IPv4 address.  
Check: github.com showed an IP and nonexistent.invalid showed Resolved=False. I can also use nslookup.

Part 4: HTTP  
What: New-CheckerHttpClient and Test-Http.  
Why: DNS only says the name has an address. HTTP shows if the site really answers, and how fast.  
How: HttpClient with a 10 second timeout and automatic redirects. A Stopwatch measures the time until the headers arrive (ResponseHeadersRead), so the page body is not downloaded. The HTTP client accepts any certificate, because the certificate has its own check and I still want to see the HTTP status of sites with bad certificates.  
Errors: .NET wraps errors inside other errors, so Test-IsTimeout looks through the whole chain to find a timeout, and Get-RootMessage finds the real message.  
Check: 200 for microsoft and github, 503 and 404 for httpbin, about 5 seconds for delay/5.

Part 5: certificate  
What: Get-CertificateInfo.  
Why: expired or wrong certificates make browsers show a warning, and customers leave. The task wants the details even when the certificate is invalid.  
How: TcpClient connects (with a timeout), SslStream starts the TLS handshake with AuthenticateAsClient. During the handshake .NET calls my callback and gives me the certificate, the chain status and the error flags. I save them and return true, so the handshake always finishes. Then I decide:
- Expired: NotAfter is in the past.
- Days left: NotAfter minus now, in whole days.
- Hostname: the name mismatch flag.
- Trusted: no chain problems. I ignore NotTimeValid there because that is just "expired", and I report it separately.  
Check: expired.badssl.com showed -4248 days. wrong.host.badssl.com showed hostnameOk=False. self-signed.badssl.com showed trusted=False. I also compared with curl.exe -v, which said SEC_E_UNTRUSTED_ROOT.  
What can go wrong: a slow server can time out. Revocation is not checked.

Part 6: status rules  
What: Get-Verdict.  
Why: the rules from the task are in one place, so they are easy to read and to change.  
How: two lists, one for critical and one for warning reasons. Each rule adds a text to one of them. If the critical list has something the status is CRITICAL, else if the warning list has something it is WARNING, else OK. The reason text contains all the problems.  
My decisions: a final 3xx answer and a status below 200 are WARNING. A URL that is not valid http or https is CRITICAL.  
Check: the last run gave 2 OK, 3 WARNING and 5 CRITICAL, as expected.

Part 7: table, CSV and exit code  
What: Invoke-UrlCheck, the loop with try/catch, Format-Table, Export-Csv and Get-ExitCodeForResults.  
Why: the task needs a table, a CSV file and an exit code.  
How: every URL goes through Invoke-UrlCheck inside try/catch. The results are collected in $results. Format-Table shows the required columns. Export-Csv writes all columns, including issuer, trusted and hostname match. The exit code is 2 if there is a CRITICAL, 1 if the worst is WARNING, and 0 if all are OK.  
Check: the table had 10 rows, Import-Csv showed the same 10 rows, and $LASTEXITCODE was 2.

Part 8: final tests and cleanup
- Full run on the real list.
- Missing file and empty file: exit code 3.
- The editor showed a warning about the variable name $sender in the callback (it is a built-in PowerShell variable). I renamed it to $unusedSender. PowerShell 7.7 also warned that -NoTypeInformation is obsolete, so I removed it.
- Screenshot saved as screenshots\console-output.png.

Things I saw while testing
--------------------------
See the section "What I saw with the public test sites" in README.md. Short version: self-signed.badssl.com timed out in the first two full runs and answered normally later. The site works (curl and Invoke-WebRequest returned 200), but I did not find the cause of the delay.

Technical decisions
-------------------
- Two connections per HTTPS URL (HTTP and TLS). It is simple and gives full access to the certificate. The price is a little more traffic.
- The HTTP check ignores certificate errors and the certificate check reports them. One problem is not reported twice.
- Sequential loop. Easy to read and explain. Slow for many URLs. I could use ForEach-Object -Parallel later.
- CSV instead of JSON, because it opens in Excel.
- Exit code 3 for "the script could not run". A scheduler can tell "a site is down" from "the checker is broken".
- No retries. In production I would retry before sending an alert.

Limits and what I would improve
-------------------------------
Limits are listed in README.md. Improvements: retries before alerting, parallel checks, JSON output, check the whole certificate chain, revocation check, a Dockerfile and a Kubernetes CronJob, a webhook for CRITICAL results.
