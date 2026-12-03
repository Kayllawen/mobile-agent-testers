# Windows version of setup.sh (PowerShell 5.1 or 7). Run it to set up or upgrade the repo:
#   powershell -ExecutionPolicy Bypass -File .\setup.ps1
# 1. creates the results key pair (private half stays on this PC)
# 2. creates a separate app-artifact key pair and stores its private half as a secret
# 3. asks for your Claude token (subscription) or API key and stores it as a secret
# 4. commits and pushes only the two public keys
$ErrorActionPreference = "Continue"
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { Write-Host "Install the GitHub CLI: winget install --id GitHub.cli"; exit 1 }
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Write-Host "Install Git: winget install --id Git.Git"; exit 1 }
gh auth status *> $null; if ($LASTEXITCODE -ne 0) { Write-Host "Run: gh auth login"; exit 1 }

# openssl ships with Git for Windows
$openssl = (Get-Command openssl -ErrorAction SilentlyContinue).Source
if (-not $openssl) {
  $gitDir = Split-Path (Split-Path (Get-Command git).Source)
  $openssl = @("$gitDir\usr\bin\openssl.exe", "$env:ProgramFiles\Git\usr\bin\openssl.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
}
if (-not $openssl) { Write-Host "openssl not found: install Git for Windows (winget install --id Git.Git)"; exit 1 }

$originUrl = git remote get-url origin
if ($LASTEXITCODE -ne 0 -or -not $originUrl) { Write-Error "This repo needs an origin remote"; exit 1 }
$repo = gh repo view $originUrl --json nameWithOwner -q .nameWithOwner
if ($LASTEXITCODE -ne 0 -or -not $repo) { Write-Error "Cannot find origin repo: $originUrl"; exit 1 }
Write-Host "Setting up agent testers for $repo"
if ((gh repo view $repo --json visibility -q .visibility) -eq "PRIVATE") {
  Write-Host "Note: $repo is private. GitHub's runners are only free for public repos: here each macOS minute counts ten times against your Actions minutes."
}
$keyDir = Join-Path $HOME ".mobile-agent-testers"
New-Item -ItemType Directory -Force -Path $keyDir | Out-Null
$priv = Join-Path $keyDir (($repo -replace "/", "_") + ".pem")
if (-not (Test-Path $priv)) {
  & $openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 -out $priv
  Write-Host "Private key created: $priv (keep it safe, never commit it)"
}
& $openssl pkey -in $priv -pubout -out results_public.pem

$appPriv = Join-Path $keyDir (($repo -replace "/", "_") + "_app_artifact.pem")
if (-not (Test-Path $appPriv)) {
  & $openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 -out $appPriv
  if ($LASTEXITCODE -ne 0) { Write-Error "Could not create the app artifact private key"; exit 1 }
  Write-Host "App artifact private key created: $appPriv (keep it safe, never commit it)"
}
& $openssl pkey -in $appPriv -pubout -out app_artifact_public.pem
if ($LASTEXITCODE -ne 0) { Write-Error "Could not create the app artifact public key"; exit 1 }
# Keep the secret in sync with the public key, including when setup runs again.
Get-Content -Raw -Encoding Ascii $appPriv | gh secret set APP_ARTIFACT_PRIVATE_KEY -R $repo
if ($LASTEXITCODE -ne 0) { Write-Error "Could not set APP_ARTIFACT_PRIVATE_KEY"; exit 1 }
Write-Host "Secret APP_ARTIFACT_PRIVATE_KEY set"

$secrets = (gh secret list -R $repo --json name -q ".[].name") -split "`n"
if (($secrets -notcontains "CLAUDE_CODE_OAUTH_TOKEN") -and ($secrets -notcontains "ANTHROPIC_API_KEY")) {
  Write-Host ""
  Write-Host "Claude access. Either:"
  Write-Host "  1) a Claude Pro/Max subscription: run 'claude setup-token' in another terminal and paste the token"
  Write-Host "  2) an Anthropic API key (pay per token)"
  do { $choice = Read-Host "Choose 1 or 2" } while (($choice -ne "1") -and ($choice -ne "2"))
  $name = if ($choice -eq "2") { "ANTHROPIC_API_KEY" } else { "CLAUDE_CODE_OAUTH_TOKEN" }
  $prefix = if ($choice -eq "2") { "sk-ant-api" } else { "sk-ant-oat" }
  do {
    $secure = Read-Host "Paste it (hidden)" -AsSecureString
    $plain = ([Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))).Trim()
    if (-not $plain) { Write-Host "Nothing pasted, try again." }
  } while (-not $plain)
  if (-not $plain.StartsWith($prefix)) { Write-Host "Warning: it does not start with $prefix." }
  gh secret set $name -R $repo --body $plain
  Remove-Variable plain
  Write-Host "Secret $name set"
}

git add -- results_public.pem app_artifact_public.pem
git diff --cached --quiet -- results_public.pem app_artifact_public.pem
if ($LASTEXITCODE -ne 0) {
  git commit -qm "Add encryption public keys" -- results_public.pem app_artifact_public.pem
  git push -q $originUrl HEAD
  Write-Host "Encryption public keys committed and pushed"
}
Write-Host ""
Write-Host "Done. Run the demo (2 Android + 2 iOS testers on the demo app, about 20 min):"
Write-Host "  gh workflow run agent-testers.yml -R $repo"
Write-Host "Follow it:"
Write-Host "  gh run watch -R $repo"
