FROM mcr.microsoft.com/powershell:latest
WORKDIR /app
COPY health-check.ps1 urls.txt ./
ENTRYPOINT ["pwsh", "-NoProfile", "-File", "/app/health-check.ps1"]