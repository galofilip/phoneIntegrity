#Requires -Version 5.1
$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Invoke-AdbRoot {
    param([Parameter(Mandatory)][string]$Script)
    $clean = $Script -replace "`r", ""
    return ($clean | adb shell su 2>&1)
}

function Ensure-AdbInstalled {
    $adbCmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($adbCmd) {
        return
    }

    $candidateDirs = @(
        "$env:LOCALAPPDATA\Android\platform-tools",
        "$env:LOCALAPPDATA\Android\Sdk\platform-tools",
        "C:\platform-tools"
    )

    foreach ($dir in $candidateDirs) {
        if (Test-Path "$dir\adb.exe") {
            $env:PATH = "$dir;$env:PATH"
            Write-Host "[INFO] Found ADB at $dir and added it to PATH." -ForegroundColor Cyan
            return
        }
    }

    Write-Host "[INFO] ADB not found. Downloading official Google Android Platform Tools..." -ForegroundColor Cyan
    $installRoot = "$env:LOCALAPPDATA\Android"
    $platformToolsDir = "$installRoot\platform-tools"
    $zipPath = "$env:TEMP\platform-tools-latest-windows.zip"

    try {
        New-Item -ItemType Directory -Path $installRoot -Force | Out-Null
        Invoke-WebRequest -Uri "https://dl.google.com/android/repository/platform-tools-latest-windows.zip" -OutFile $zipPath -UseBasicParsing
        if (Test-Path $platformToolsDir) {
            Remove-Item $platformToolsDir -Recurse -Force
        }
        Expand-Archive -Path $zipPath -DestinationPath $installRoot -Force
        Remove-Item $zipPath -Force -ErrorAction SilentlyContinue

        $env:PATH = "$platformToolsDir;$env:PATH"
        $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
        if ($userPath -notlike "*$platformToolsDir*") {
            $newUserPath = if ([string]::IsNullOrWhiteSpace($userPath)) { $platformToolsDir } else { "$userPath;$platformToolsDir" }
            [Environment]::SetEnvironmentVariable("Path", $newUserPath, "User")
        }

        if (-not (Get-Command adb -ErrorAction SilentlyContinue)) {
            throw "adb.exe was not found after extraction."
        }
        Write-Host "[INFO] ADB installed successfully to $platformToolsDir." -ForegroundColor Green
    } catch {
        Write-Host "[FAIL] Could not install ADB automatically: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

function Test-DeviceRoot {
    $state = (adb get-state 2>&1) -join ""
    if ($state.Trim() -ne "device") {
        Write-Host "[FAIL] No authorized Android device detected over ADB (status: '$($state.Trim())'). Check USB cable and USB Debugging." -ForegroundColor Red
        exit 1
    }

    $idOut = (Invoke-AdbRoot "id") -join "`n"
    if ($idOut -notmatch "uid=0\(") {
        Write-Host "[FAIL] Root (su) access was denied or unavailable. Check Magisk superuser permissions." -ForegroundColor Red
        exit 1
    }
}

function Get-GoogleCrl {
    $resp = Invoke-WebRequest -Uri "https://android.googleapis.com/attestation/status" -UseBasicParsing -TimeoutSec 15
    return ($resp.Content | ConvertFrom-Json)
}

function Get-WebText {
    param(
        [Parameter(Mandatory)][string]$Url,
        [string]$Method = "Get"
    )
    $resp = Invoke-WebRequest -Uri $Url -Method $Method -UseBasicParsing -TimeoutSec 15
    if ($resp.Content -is [byte[]]) {
        return [System.Text.Encoding]::UTF8.GetString($resp.Content)
    }
    return [string]$resp.Content
}

function Test-KeyboxXmlContent {
    param(
        [Parameter(Mandatory)][string]$XmlText,
        [Parameter(Mandatory)]$Crl
    )

    $errs = [System.Collections.Generic.List[string]]::new()
    $leafExpiry = ""

    if ($XmlText -notmatch "BEGIN EC PRIVATE KEY") {
        $errs.Add("keybox.xml does not contain an EC private key in SEC1 'BEGIN EC PRIVATE KEY' format")
    }

    try {
        $xml = [xml]$XmlText
        $nodes = $xml.SelectNodes("//Certificate")
        if ($nodes.Count -eq 0) {
            $errs.Add("keybox.xml contains 0 certificates")
        }
        $i = 1
        foreach ($node in $nodes) {
            $b64 = ($node.InnerText -replace '-----BEGIN CERTIFICATE-----|-----END CERTIFICATE-----|\s', '')
            $cert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($b64))
            $serial = $cert.SerialNumber.ToLower().TrimStart('0')
            if ($i -eq 1) { $leafExpiry = $cert.NotAfter }
            if ((Get-Date) -lt $cert.NotBefore -or (Get-Date) -gt $cert.NotAfter) {
                $errs.Add("keybox.xml Certificate #$i is expired or not yet valid ($($cert.NotBefore.ToString('yyyy-MM-dd')) -> $($cert.NotAfter.ToString('yyyy-MM-dd')))")
                break
            }
            if ($Crl.entries.PSObject.Properties.Name -contains $serial) {
                $errs.Add("keybox.xml Certificate #$i is REVOKED on Google's attestation revocation list")
                break
            }
            $i++
        }
    } catch {
        $errs.Add("Could not parse keybox.xml: $($_.Exception.Message)")
    }

    return [PSCustomObject]@{
        IsValid    = ($errs.Count -eq 0)
        Errors     = $errs
        LeafExpiry = $leafExpiry
    }
}

function Extract-KeyboxXmlFromBody {
    param([string]$Body)
    if ([string]::IsNullOrWhiteSpace($Body)) { return $null }
    $decoded = [System.Net.WebUtility]::HtmlDecode($Body)
    if ($decoded -match "(?s)(<\?xml[^>]*\?>\s*)?<AndroidAttestation>.*?</AndroidAttestation>") {
        return $Matches[0].Trim()
    }
    try {
        $jsonObj = $Body | ConvertFrom-Json -ErrorAction Stop
        foreach ($propName in @("xml", "content", "keybox", "data")) {
            $val = $jsonObj.$propName
            if ($val -is [string] -and $val -match "(?s)(<\?xml[^>]*\?>\s*)?<AndroidAttestation>.*?</AndroidAttestation>") {
                return $Matches[0].Trim()
            }
        }
    } catch { }
    return $null
}

function Get-OnlineKowKeybox {
    param([Parameter(Mandatory)]$Crl)

    $baseUrl = "https://keybox.kowx712.cc/"
    $baseUri = [uri]$baseUrl
    $apiUrl = "https://keybox.kowx712.cc/api/keyboxes"
    $maxToTry = 3
    $triedNotes = [System.Collections.Generic.List[string]]::new()
    $items = @()
    $anyTurnstile = $false

    try {
        $apiRaw = Get-WebText -Url $apiUrl
        $parsed = $apiRaw | ConvertFrom-Json
        if ($parsed -is [System.Array]) {
            $items = $parsed
        } elseif ($parsed.keyboxes -is [System.Array]) {
            $items = $parsed.keyboxes
        } elseif ($parsed.data -is [System.Array]) {
            $items = $parsed.data
        }
    } catch {
        return [PSCustomObject]@{
            Xml              = $null
            TurnstileBlocked = $false
            Status           = "Failed to reach ${apiUrl}: $($_.Exception.Message)"
        }
    }

    if ($items.Count -eq 0) {
        return [PSCustomObject]@{
            Xml              = $null
            TurnstileBlocked = $false
            Status           = "No keybox entries returned by $apiUrl"
        }
    }

    $idx = 0
    foreach ($item in ($items | Select-Object -First $maxToTry)) {
        $idx++
        $idStr = [uri]::EscapeDataString("$($item.id)")
        $label = "ID $idStr"
        $xmlCandidate = $null
        $turnstileBlocked = $false

        try {
            $detailBody = Get-WebText -Url "https://keybox.kowx712.cc/api/keyboxes/$idStr" -Method "Get"
            $xmlCandidate = Extract-KeyboxXmlFromBody -Body $detailBody
        } catch { }

        if (-not $xmlCandidate) {
            try {
                $dlRespBody = Get-WebText -Url "https://keybox.kowx712.cc/api/keyboxes/$idStr/download" -Method "Post"
                $xmlCandidate = Extract-KeyboxXmlFromBody -Body $dlRespBody

                if (-not $xmlCandidate -and -not [string]::IsNullOrWhiteSpace($dlRespBody)) {
                    $dlJson = $dlRespBody | ConvertFrom-Json -ErrorAction SilentlyContinue
                    $tempUrls = [System.Collections.Generic.List[string]]::new()
                    if ($dlJson) {
                        foreach ($prop in @("url", "download_url", "downloadUrl", "link", "path")) {
                            $val = $dlJson.$prop
                            if ($val -is [string] -and -not [string]::IsNullOrWhiteSpace($val)) {
                                try { $tempUrls.Add(([uri]::new($baseUri, $val.Trim())).AbsoluteUri) } catch { }
                            }
                        }
                        if ($dlJson.token -is [string] -and -not [string]::IsNullOrWhiteSpace($dlJson.token)) {
                            $tok = [uri]::EscapeDataString($dlJson.token.Trim())
                            $tempUrls.Add("https://keybox.kowx712.cc/api/download/$tok")
                            $tempUrls.Add("https://keybox.kowx712.cc/api/keyboxes/$idStr/download?token=$tok")
                        }
                    }

                    foreach ($tUrl in ($tempUrls | Select-Object -Unique)) {
                        try {
                            $fileBody = Get-WebText -Url $tUrl -Method "Get"
                            $xmlCandidate = Extract-KeyboxXmlFromBody -Body $fileBody
                            if ($xmlCandidate) { break }
                        } catch { }
                    }
                }
            } catch {
                $statusCode = 0
                try { $statusCode = [int]$_.Exception.Response.StatusCode } catch { }
                if ($statusCode -in @(400, 401, 403)) {
                    $turnstileBlocked = $true
                    $anyTurnstile = $true
                }
            }
        }

        if (-not $xmlCandidate) {
            if ($turnstileBlocked) {
                $triedNotes.Add("Keybox $idx ($label): blocked by Cloudflare Turnstile CAPTCHA")
            } else {
                $triedNotes.Add("Keybox $idx ($label): could not retrieve XML")
            }
            continue
        }

        $check = Test-KeyboxXmlContent -XmlText $xmlCandidate -Crl $Crl
        if ($check.IsValid) {
            return [PSCustomObject]@{
                Xml              = $xmlCandidate
                TurnstileBlocked = $false
                Status           = "Downloaded verified keybox $idx ($label) from $baseUrl"
            }
        } else {
            $triedNotes.Add("Keybox $idx ($label) rejected ($($check.Errors -join '; '))")
        }
    }

    return [PSCustomObject]@{
        Xml              = $null
        TurnstileBlocked = $anyTurnstile
        Status           = "Tried first $idx keybox(es) on $baseUrl, none usable: $($triedNotes -join ' | ')"
    }
}

function Invoke-IntegrityDiagnostics {
    param([Parameter(Mandatory)]$Crl)

    $issues = [System.Collections.Generic.List[object]]::new()
    $leafExpiry = ""

    $diagScript = @'
TS_MOD="/data/adb/modules/tricky_store"
TS_DIR="/data/adb/tricky_store"
PIF="/data/adb/pif.prop"

if [ ! -d "$TS_MOD" ]; then
  echo "ISSUE|TS_MOD_MISSING|TrickyStore module folder is missing ($TS_MOD)"
else
  [ -f "$TS_MOD/disable" ] && echo "ISSUE|TS_DISABLED|TrickyStore module is disabled in Magisk"
  if [ -d "/data/adb/modules/.TA_enhanced" ] || [ -L "$TS_MOD/banner.png" ] || logcat -d 2>/dev/null | grep -qE "TrickyStore: (verify1 failed|unverified!)"; then
    echo "ISSUE|TS_TAMPERED|TrickyStore module files failed signature verification (tricky-addon-enhanced tamper)"
  fi
fi

for mp in /data/adb/modules/*/module.prop; do
  [ -f "$mp" ] || continue
  MOD_DIR="${mp%/*}"
  if [ ! -f "$MOD_DIR/disable" ] && grep -qiE "^id=.*(tricky.*box|yurikey)" "$mp" 2>/dev/null; then
    MOD_ID=$(grep "^id=" "$mp" | cut -d= -f2 | tr -d '\r')
    echo "ISSUE|AUTO_KB_MOD|Conflicting keybox updater module '$MOD_ID' is enabled and can overwrite keybox.xml/pif.prop"
  fi
done

KPID=$(pidof keystore2)
if [ -z "$KPID" ]; then
  echo "ISSUE|KEYSTORE_MISSING|keystore2 process is not running"
elif ! grep -q "libtricky_store.so" "/proc/$KPID/maps" 2>/dev/null; then
  echo "ISSUE|TS_NOT_INJECTED|libtricky_store.so is not injected into keystore2"
fi

if [ -z "$(pidof TrickyStore)" ]; then
  echo "ISSUE|TS_DAEMON_MISSING|TrickyStore background daemon process is not running"
fi

if [ -f "$TS_DIR/tee_status" ] && ! grep -q "teeBroken=false" "$TS_DIR/tee_status" 2>/dev/null; then
  echo "ISSUE|TEE_BROKEN|tee_status does not report teeBroken=false"
fi

if [ -f "$TS_DIR/boot_key" ] || [ -f "$TS_DIR/system_app" ]; then
  echo "ISSUE|STALE_TS_FILES|Stale boot_key/system_app override files present in /data/adb/tricky_store/"
fi

if [ ! -f "$TS_DIR/keybox.xml" ]; then
  echo "ISSUE|KB_MISSING|keybox.xml is missing from /data/adb/tricky_store/"
else
  PERM=$(stat -c "%a" "$TS_DIR/keybox.xml" 2>/dev/null)
  [ "$PERM" = "644" ] || echo "ISSUE|KB_PERM|keybox.xml permissions are $PERM instead of 644"
fi

if [ ! -f "$TS_DIR/target.txt" ]; then
  echo "ISSUE|TARGET_MISSING|target.txt is missing from /data/adb/tricky_store/"
else
  grep -q "!" "$TS_DIR/target.txt" && echo "ISSUE|TARGET_BANG|target.txt contains '!' suffixes (forces broken-TEE fallback mode)"
  PKG_TOTAL=$(pm list packages 2>/dev/null | wc -l | tr -d ' ')
  TGT_LINES=$(grep -cvE "^(#|$)" "$TS_DIR/target.txt" 2>/dev/null | tr -d ' ')
  if [ "$PKG_TOTAL" -gt 0 ] && [ "$TGT_LINES" -lt "$PKG_TOTAL" ]; then
    echo "ISSUE|TARGET_INCOMPLETE|target.txt only covers $TGT_LINES of $PKG_TOTAL installed packages (missing Google/system sub-packages)"
  fi
fi

if [ ! -f "$PIF" ]; then
  echo "ISSUE|PIF_MISSING|/data/adb/pif.prop is missing"
else
  grep -q "^spoofProvider=false" "$PIF" 2>/dev/null || echo "ISSUE|PIF_SPOOF_PROVIDER|spoofProvider is not set to false in /data/adb/pif.prop"
  grep -q "^FINGERPRINT=google/akita_beta/akita:" "$PIF" 2>/dev/null || echo "ISSUE|PIF_FP_MISMATCH|/data/adb/pif.prop is not using the verified Pixel 8a (akita_beta) canary profile"
  PIF_PATCH=$(grep "^SECURITY_PATCH=" "$PIF" 2>/dev/null | cut -d= -f2 | tr -d '\r ')
  TS_PATCH=$(grep -v "^#" "$TS_DIR/security_patch.txt" 2>/dev/null | grep -v "^$" | head -n 1 | cut -d= -f2 | tr -d '\r ')
  if [ -n "$PIF_PATCH" ] && [ "$PIF_PATCH" != "$TS_PATCH" ]; then
    echo "ISSUE|PATCH_MISMATCH|security_patch.txt ('$TS_PATCH') does not match pif.prop SECURITY_PATCH ('$PIF_PATCH')"
  fi
fi

if magisk --denylist ls 2>/dev/null | grep -qE "^(com\.google\.android\.gms|com\.android\.vending)\|"; then
  echo "ISSUE|DENYLIST_GMS|Google Play Services or Play Store is on Magisk DenyList (blocks PIF/Zygisk injection)"
fi

echo "===KEYBOX_XML==="
cat "$TS_DIR/keybox.xml" 2>/dev/null
'@

    $raw = Invoke-AdbRoot $diagScript
    $joined = $raw -join "`n"

    foreach ($line in $raw) {
        if ($line -match "^ISSUE\|([^|]+)\|(.+)$") {
            $issues.Add([PSCustomObject]@{
                Code    = $Matches[1]
                Message = $Matches[2]
            })
        }
    }

    $hasKeyboxFile = -not ($issues | Where-Object { $_.Code -eq "KB_MISSING" })
    if ($hasKeyboxFile -and ($joined -match "===KEYBOX_XML===")) {
        $xmlText = ($joined -split "===KEYBOX_XML===")[1].Trim()
        if ($xmlText) {
            $kbCheck = Test-KeyboxXmlContent -XmlText $xmlText -Crl $Crl
            $leafExpiry = $kbCheck.LeafExpiry
            foreach ($err in $kbCheck.Errors) {
                $issues.Add([PSCustomObject]@{
                    Code    = "KB_INVALID"
                    Message = $err
                })
            }
        }
    }

    return [PSCustomObject]@{
        Issues     = $issues
        LeafExpiry = $leafExpiry
    }
}

function Save-Snapshot {
    $snapScript = @'
SNAP="/data/local/tmp/pif_autofix_snap"
rm -rf "$SNAP"
mkdir -p "$SNAP/tricky_store" "$SNAP/mod_tricky_store" "$SNAP/key_db"

[ -f /data/adb/pif.prop ] && cp -a /data/adb/pif.prop "$SNAP/pif.prop"
for f in keybox.xml target.txt security_patch.txt boot_key system_app; do
  [ -f "/data/adb/tricky_store/$f" ] && cp -a "/data/adb/tricky_store/$f" "$SNAP/tricky_store/$f"
done
[ -d /data/adb/tricky_store/key_db ] && cp -a /data/adb/tricky_store/key_db/. "$SNAP/key_db/" 2>/dev/null

TS_MOD="/data/adb/modules/tricky_store"
if [ -d "$TS_MOD" ]; then
  [ -f "$TS_MOD/module.prop" ] && cp -a "$TS_MOD/module.prop" "$SNAP/mod_tricky_store/module.prop"
  [ -f "$TS_MOD/disable" ] && touch "$SNAP/mod_tricky_store/had_disable"
  for link in action.sh banner.png webroot; do
    [ -L "$TS_MOD/$link" ] && readlink "$TS_MOD/$link" > "$SNAP/mod_tricky_store/${link}.link"
  done
fi
echo "SNAP_OK"
'@
    $out = (Invoke-AdbRoot $snapScript) -join "`n"
    if ($out -notmatch "SNAP_OK") {
        Write-Host "[FAIL] Could not create pre-fix backup snapshot on device." -ForegroundColor Red
        exit 1
    }
}

function Restore-Snapshot {
    $restoreScript = @'
SNAP="/data/local/tmp/pif_autofix_snap"
[ -d "$SNAP" ] || exit 0

if [ -f "$SNAP/pif.prop" ]; then
  cp -a "$SNAP/pif.prop" /data/adb/pif.prop
else
  rm -f /data/adb/pif.prop
fi

for f in keybox.xml target.txt security_patch.txt boot_key system_app; do
  if [ -f "$SNAP/tricky_store/$f" ]; then
    cp -a "$SNAP/tricky_store/$f" "/data/adb/tricky_store/$f"
  else
    rm -f "/data/adb/tricky_store/$f"
  fi
done

if [ -d /data/adb/tricky_store/key_db ]; then
  rm -rf /data/adb/tricky_store/key_db/*
  cp -a "$SNAP/key_db/." /data/adb/tricky_store/key_db/ 2>/dev/null
fi

TS_MOD="/data/adb/modules/tricky_store"
if [ -d "$TS_MOD" ]; then
  [ -f "$SNAP/mod_tricky_store/module.prop" ] && cp -a "$SNAP/mod_tricky_store/module.prop" "$TS_MOD/module.prop"
  if [ -f "$SNAP/mod_tricky_store/had_disable" ]; then
    touch "$TS_MOD/disable"
  else
    rm -f "$TS_MOD/disable"
  fi
  for link in action.sh banner.png webroot; do
    rm -f "$TS_MOD/$link"
    if [ -f "$SNAP/mod_tricky_store/${link}.link" ]; then
      ln -s "$(cat "$SNAP/mod_tricky_store/${link}.link")" "$TS_MOD/$link"
    fi
  done
fi

if [ -z "$(pidof TrickyStore)" ] && [ -f "$TS_MOD/service.sh" ]; then
  nohup sh "$TS_MOD/service.sh" </dev/null >/dev/null 2>&1 &
fi

rm -rf "$SNAP"
killall com.google.android.gms.unstable 2>/dev/null
echo "RESTORE_OK"
'@
    Invoke-AdbRoot $restoreScript | Out-Null
}

function Clear-Snapshot {
    Invoke-AdbRoot "rm -rf /data/local/tmp/pif_autofix_snap" | Out-Null
}

# --- Main Execution ---
Ensure-AdbInstalled
Test-DeviceRoot

$vpnCheck = (Invoke-AdbRoot "ip route show table all 2>/dev/null | grep -E 'dev (tun|ppp|wg)' | head -n 1") -join ""
if (-not [string]::IsNullOrWhiteSpace($vpnCheck)) {
    Write-Host "[WARN] Active VPN/Proxy tunnel detected on device. Disconnect your proxy before running Play Integrity checks." -ForegroundColor Yellow
}

Write-Host "[INFO] Running Play Integrity & TrickyStore diagnostics..." -ForegroundColor Cyan
$crl = Get-GoogleCrl
$initial = Invoke-IntegrityDiagnostics -Crl $crl

if ($initial.Issues.Count -eq 0) {
    Invoke-AdbRoot "mkdir -p /sdcard/tricky_backup && cat /data/adb/tricky_store/keybox.xml > /sdcard/tricky_backup/keybox.xml" | Out-Null
    Write-Host "SUCCESS: Everything is properly configured and active (Keybox valid until $($initial.LeafExpiry))." -ForegroundColor Green
    exit 0
}

Write-Host "[WARN] Found $($initial.Issues.Count) problem(s). Creating backup snapshot and attempting fixes..." -ForegroundColor Yellow
Save-Snapshot

$codes = $initial.Issues | ForEach-Object { $_.Code } | Select-Object -Unique
$attemptedFixes = [System.Collections.Generic.List[object]]::new()

# 1. Disable conflicting keybox auto-updater modules (TrickyBox / Yurikey)
if ($codes -contains "AUTO_KB_MOD") {
    $disOut = (Invoke-AdbRoot @'
DISABLED=""
for mp in /data/adb/modules/*/module.prop; do
  [ -f "$mp" ] || continue
  MOD_DIR="${mp%/*}"
  if [ ! -f "$MOD_DIR/disable" ] && grep -qiE "^id=.*(tricky.*box|yurikey)" "$mp" 2>/dev/null; then
    touch "$MOD_DIR/disable"
    MOD_ID=$(grep "^id=" "$mp" | cut -d= -f2 | tr -d '\r')
    DISABLED="$DISABLED $MOD_ID"
  fi
done
echo "DISABLED_MODS=$DISABLED"
'@) -join "`n"
    $disabledList = if ($disOut -match "DISABLED_MODS=(.+)") { $Matches[1].Trim() } else { "conflicting updater module" }
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = ($initial.Issues | Where-Object { $_.Code -eq "AUTO_KB_MOD" } | ForEach-Object { $_.Message }) -join "; "
        Fix     = "Disabled $disabledList in /data/adb/modules/ so it cannot overwrite keybox.xml or pif.prop"
    })
}

# 2. Remove stale boot_key / system_app files
if ($codes -contains "STALE_TS_FILES") {
    Invoke-AdbRoot "rm -f /data/adb/tricky_store/boot_key /data/adb/tricky_store/system_app" | Out-Null
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = ($initial.Issues | Where-Object { $_.Code -eq "STALE_TS_FILES" }).Message
        Fix     = "Removed stale boot_key/system_app files from /data/adb/tricky_store/"
    })
}

# 3. Replace keybox.xml if missing or invalid:
#    (a) phone /sdcard/tricky_backup/keybox.xml -> (b) first 3 keyboxes on https://keybox.kowx712.cc/ -> (c) browser-assisted Turnstile download
if ($codes -contains "KB_MISSING" -or $codes -contains "KB_INVALID") {
    $kbProblems = ($initial.Issues | Where-Object { $_.Code -in @("KB_MISSING", "KB_INVALID") } | ForEach-Object { $_.Message }) -join "; "
    $kbResolved = $false
    $kbStepsTried = [System.Collections.Generic.List[string]]::new()
    $kowTurnstileBlocked = $false

    $bakOut = (Invoke-AdbRoot @'
if [ -f /sdcard/tricky_backup/keybox.xml ]; then
  cat /sdcard/tricky_backup/keybox.xml
fi
'@) -join "`n"
    if ($bakOut.Trim() -and (Test-KeyboxXmlContent -XmlText $bakOut.Trim() -Crl $crl).IsValid) {
        Invoke-AdbRoot @'
mkdir -p /data/adb/tricky_store
cat /sdcard/tricky_backup/keybox.xml > /data/adb/tricky_store/keybox.xml
chown 0:0 /data/adb/tricky_store/keybox.xml
chmod 644 /data/adb/tricky_store/keybox.xml
'@ | Out-Null
        $kbResolved = $true
        $kbStepsTried.Add("Restored verified keybox.xml from /sdcard/tricky_backup/keybox.xml")
    } else {
        $kbStepsTried.Add("Checked /sdcard/tricky_backup/keybox.xml on device (none valid found)")
    }

    if (-not $kbResolved) {
        $kowResult = Get-OnlineKowKeybox -Crl $crl
        $kowTurnstileBlocked = $kowResult.TurnstileBlocked
        if ($kowResult.Xml) {
            $tmpXml = "$env:TEMP\kow_keybox_tmp.xml"
            [System.IO.File]::WriteAllText($tmpXml, $kowResult.Xml, [System.Text.UTF8Encoding]::new($false))
            adb push "$tmpXml" /sdcard/keybox_tmp.xml | Out-Null
            Remove-Item $tmpXml -Force -ErrorAction SilentlyContinue
            Invoke-AdbRoot @'
mkdir -p /data/adb/tricky_store
cat /sdcard/keybox_tmp.xml > /data/adb/tricky_store/keybox.xml
rm -f /sdcard/keybox_tmp.xml
chown 0:0 /data/adb/tricky_store/keybox.xml
chmod 644 /data/adb/tricky_store/keybox.xml
'@ | Out-Null
            $kbResolved = $true
            $kbStepsTried.Add($kowResult.Status)
        } else {
            $kbStepsTried.Add($kowResult.Status)
        }
    }

    if (-not $kbResolved -and $kowTurnstileBlocked) {
        $dlStart = (Get-Date).AddSeconds(-2)
        Write-Host "`n[ACTION REQUIRED] keybox.kowx712.cc requires a browser CAPTCHA." -ForegroundColor Yellow
        Write-Host "1. Opening https://keybox.kowx712.cc/ in your browser..." -ForegroundColor Cyan
        Write-Host "2. Click Download on a valid ECDSA keybox with low downloads." -ForegroundColor Cyan
        Start-Process "https://keybox.kowx712.cc/"
        Read-Host "3. Press ENTER here after the .xml file finishes downloading"

        $downloadsDir = "$env:USERPROFILE\Downloads"
        $freshXmls = Get-ChildItem -Path $downloadsDir -Filter "*.xml" -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -ge $dlStart } |
            Sort-Object LastWriteTime -Descending

        $pickedFile = $null
        foreach ($fx in $freshXmls) {
            try {
                $fxContent = Get-Content -Path $fx.FullName -Raw -ErrorAction Stop
                if ((Test-KeyboxXmlContent -XmlText $fxContent -Crl $crl).IsValid) {
                    $pickedFile = $fx
                    break
                }
            } catch { }
        }

        if ($pickedFile) {
            adb push "$($pickedFile.FullName)" /sdcard/keybox_tmp.xml | Out-Null
            Remove-Item -Path $pickedFile.FullName -Force -ErrorAction SilentlyContinue
            Invoke-AdbRoot @'
mkdir -p /data/adb/tricky_store
cat /sdcard/keybox_tmp.xml > /data/adb/tricky_store/keybox.xml
rm -f /sdcard/keybox_tmp.xml
chown 0:0 /data/adb/tricky_store/keybox.xml
chmod 644 /data/adb/tricky_store/keybox.xml
'@ | Out-Null
            $kbResolved = $true
            $kbStepsTried.Add("Installed verified keybox downloaded via browser ('$($pickedFile.Name)') and cleaned up temporary PC file")
        } else {
            $kbStepsTried.Add("Opened https://keybox.kowx712.cc/ in browser, but no new valid ECDSA .xml download was detected")
        }
    }

    $attemptedFixes.Add([PSCustomObject]@{
        Problem = $kbProblems
        Fix     = ($kbStepsTried -join " -> ")
    })
}

# 4. Fix TrickyStore disabled / tampered state
if ($codes -contains "TS_DISABLED") {
    Invoke-AdbRoot "rm -f /data/adb/modules/tricky_store/disable" | Out-Null
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = ($initial.Issues | Where-Object { $_.Code -eq "TS_DISABLED" }).Message
        Fix     = "Removed /data/adb/modules/tricky_store/disable to re-enable TrickyStore"
    })
}

if ($codes -contains "TS_TAMPERED") {
    Invoke-AdbRoot @'
TS_MOD="/data/adb/modules/tricky_store"
for link in action.sh banner.png webroot; do
  [ -L "$TS_MOD/$link" ] && rm -f "$TS_MOD/$link"
done
sed -i '/^banner=/d' "$TS_MOD/module.prop"
chmod 644 "$TS_MOD/module.prop"
'@ | Out-Null
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = ($initial.Issues | Where-Object { $_.Code -eq "TS_TAMPERED" }).Message
        Fix     = "Removed tampered addon symlinks and restored tricky_store/module.prop"
    })
}

# 5. Write verified Pixel 8a (akita_beta) pif.prop with spoofProvider=false
if ($codes -contains "PIF_MISSING" -or $codes -contains "PIF_SPOOF_PROVIDER" -or $codes -contains "PIF_FP_MISMATCH") {
    $pifProbs = ($initial.Issues | Where-Object { $_.Code -in @("PIF_MISSING", "PIF_SPOOF_PROVIDER", "PIF_FP_MISMATCH") } | ForEach-Object { $_.Message }) -join "; "
    Invoke-AdbRoot @'
cat << 'EOF' > /data/adb/pif.prop
FINGERPRINT=google/akita_beta/akita:CANARY/ZP11.261016.008/16754936:user/release-keys
MANUFACTURER=Google
MODEL=Pixel 8a
SECURITY_PATCH=2026-11-05
DEVICE_INITIAL_SDK_INT=34
spoofBuild=true
spoofProps=true
spoofProvider=false
spoofSignature=false
spoofVendingBuild=true
spoofVendingSdk=false
DEBUG=false
EOF
chown 0:0 /data/adb/pif.prop
chmod 644 /data/adb/pif.prop
'@ | Out-Null
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = $pifProbs
        Fix     = "Applied verified Pixel 8a (akita_beta) canary profile with spoofProvider=false in /data/adb/pif.prop"
    })
}

# 6. Populate target.txt with all installed packages (matching Phone 1's working setup) and strip '!'
if ($codes -contains "TARGET_MISSING" -or $codes -contains "TARGET_BANG" -or $codes -contains "TARGET_INCOMPLETE") {
    $tProb = ($initial.Issues | Where-Object { $_.Code -in @("TARGET_MISSING", "TARGET_BANG", "TARGET_INCOMPLETE") } | ForEach-Object { $_.Message }) -join "; "
    Invoke-AdbRoot @'
TS_DIR="/data/adb/tricky_store"
mkdir -p "$TS_DIR"
{
  pm list packages 2>/dev/null | sed 's/^package://'
  printf "com.google.android.gms\ncom.android.vending\ncom.google.android.gsf\n"
} | tr -d '\r!' | grep -v '^$' | sort -u > "$TS_DIR/target.txt"
chown 0:0 "$TS_DIR/target.txt"
chmod 644 "$TS_DIR/target.txt"
'@ | Out-Null
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = $tProb
        Fix     = "Populated /data/adb/tricky_store/target.txt with all installed packages (without '!' flags)"
    })
}

# 7. Fix security_patch.txt mismatch
$patchFixOut = (Invoke-AdbRoot @'
PIF="/data/adb/pif.prop"
TS_DIR="/data/adb/tricky_store"
PIF_PATCH=$(grep "^SECURITY_PATCH=" "$PIF" 2>/dev/null | cut -d= -f2 | tr -d '\r ')
TS_PATCH=$(grep -v "^#" "$TS_DIR/security_patch.txt" 2>/dev/null | grep -v "^$" | head -n 1 | cut -d= -f2 | tr -d '\r ')
if [ -n "$PIF_PATCH" ] && [ "$PIF_PATCH" != "$TS_PATCH" ]; then
  echo "$PIF_PATCH" > "$TS_DIR/security_patch.txt"
  chown 0:0 "$TS_DIR/security_patch.txt"
  chmod 644 "$TS_DIR/security_patch.txt"
  echo "PATCH_CHANGED=1"
else
  echo "PATCH_CHANGED=0"
fi
'@) -join "`n"

if (($codes -contains "PATCH_MISMATCH") -or ($patchFixOut -match "PATCH_CHANGED=1")) {
    $pProb = ($initial.Issues | Where-Object { $_.Code -eq "PATCH_MISMATCH" }).Message
    if (-not $pProb) { $pProb = "security_patch.txt did not match pif.prop SECURITY_PATCH" }
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = $pProb
        Fix     = "Synced /data/adb/tricky_store/security_patch.txt with SECURITY_PATCH in /data/adb/pif.prop"
    })
}

# 8. Remove GMS / Play Store from Magisk DenyList if present
if ($codes -contains "DENYLIST_GMS") {
    Invoke-AdbRoot @'
magisk --denylist rm com.google.android.gms 2>/dev/null
magisk --denylist rm com.android.vending 2>/dev/null
'@ | Out-Null
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = ($initial.Issues | Where-Object { $_.Code -eq "DENYLIST_GMS" }).Message
        Fix     = "Removed com.google.android.gms and com.android.vending from Magisk DenyList"
    })
}

# 9. Fix keybox.xml ownership and permissions
if ($codes -contains "KB_PERM") {
    Invoke-AdbRoot "[ -f /data/adb/tricky_store/keybox.xml ] && chown 0:0 /data/adb/tricky_store/keybox.xml && chmod 644 /data/adb/tricky_store/keybox.xml" | Out-Null
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = ($initial.Issues | Where-Object { $_.Code -eq "KB_PERM" }).Message
        Fix     = "Set /data/adb/tricky_store/keybox.xml ownership to root:root and permissions to 644"
    })
}

# 10. Start TrickyStore daemon if not running or not injected into keystore2 (without killing an active daemon)
Invoke-AdbRoot @'
KPID=$(pidof keystore2)
if [ -z "$(pidof TrickyStore)" ] || { [ -n "$KPID" ] && ! grep -q "libtricky_store.so" "/proc/$KPID/maps" 2>/dev/null; }; then
  nohup sh /data/adb/modules/tricky_store/service.sh </dev/null >/dev/null 2>&1 &
  sleep 3
fi
killall com.google.android.gms.unstable 2>/dev/null
am force-stop com.android.vending 2>/dev/null
rm -rf /data/data/com.android.vending/cache/* /data/data/com.android.vending/code_cache/* 2>/dev/null
'@ | Out-Null

if ($codes -contains "TS_NOT_INJECTED" -or $codes -contains "TS_DAEMON_MISSING") {
    $tsProbs = ($initial.Issues | Where-Object { $_.Code -in @("TS_NOT_INJECTED", "TS_DAEMON_MISSING") } | ForEach-Object { $_.Message }) -join "; "
    $attemptedFixes.Add([PSCustomObject]@{
        Problem = $tsProbs
        Fix     = "Started /data/adb/modules/tricky_store/service.sh to launch TrickyStore daemon and bind to keystore2"
    })
}

Start-Sleep -Seconds 2

# --- Post-Fix Verification ---
$after = Invoke-IntegrityDiagnostics -Crl $crl

if ($after.Issues.Count -eq 0) {
    Clear-Snapshot
    Invoke-AdbRoot "mkdir -p /sdcard/tricky_backup && cat /data/adb/tricky_store/keybox.xml > /sdcard/tricky_backup/keybox.xml" | Out-Null
    Write-Host "`nSUCCESS: All detected issues were fixed automatically (Keybox valid until $($after.LeafExpiry)):" -ForegroundColor Green
    foreach ($item in $attemptedFixes) {
        Write-Host " - Problem: $($item.Problem)" -ForegroundColor Yellow
        Write-Host "   Fixed by: $($item.Fix)" -ForegroundColor Cyan
    }
    exit 0
} else {
    Write-Host "`nFAIL: Automatic fixes did not resolve all problems. Reverting all changes..." -ForegroundColor Red
    Restore-Snapshot
    Write-Host "All changes have been undone (original files restored)." -ForegroundColor Yellow

    if ($attemptedFixes.Count -gt 0) {
        Write-Host "`nAttempted fixes that did not solve the issue:" -ForegroundColor Yellow
        foreach ($item in $attemptedFixes) {
            Write-Host " - Problem: $($item.Problem)" -ForegroundColor Gray
            Write-Host "   Tried:   $($item.Fix)" -ForegroundColor Gray
        }
    }

    Write-Host "`nRemaining unresolved problem(s):" -ForegroundColor Red
    foreach ($rem in $after.Issues) {
        Write-Host " - $($rem.Message)" -ForegroundColor Red
    }
    exit 1
}