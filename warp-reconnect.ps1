$logFile = "$PSScriptRoot\warp-reconnect.log"
$wifiName = "Student"  # Change this if your Wi-Fi name is different
$maxRetries = 5
$retryDelay = 30  # seconds
$statusCheckInterval = 60  # seconds between status checks

function Write-Log {
    param ([string]$Message)
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $logEntry = "[$timestamp] $Message"
    Add-Content -Path $logFile -Value $logEntry
    Write-Host $logEntry
}

function Test-Command {
    param([string]$CommandName)
    if (-not (Get-Command $CommandName -ErrorAction SilentlyContinue)) {
        Write-Log "❌ Required command '$CommandName' not found. Exiting script."
        exit 1
    }
}

# Check for Administrator privileges
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Log "❌ This script requires Administrator privileges to run. Please restart as Administrator."
    exit 1
}

Check-Command "warp-cli"
Check-Command "netsh"

function Restart-NetworkConnection {
    param ([string]$WifiName)
    Write-Log "🔄 Reconnecting to Wi-Fi: $WifiName"
    try {
        # Disconnect from current network
        $disconnectResult = & netsh wlan disconnect 2>&1
        Write-Log "Disconnect result: $disconnectResult"
        Start-Sleep -Seconds 5
        
        # Connect to specified network
        $connectResult = & netsh wlan connect name=$WifiName 2>&1
        Write-Log "Connect result: $connectResult"
        Start-Sleep -Seconds 10
        
        # Verify connection
        $wifiStatus = & netsh wlan show interfaces
        $isConnected = $wifiStatus -like "*$WifiName*" -and $wifiStatus -like "*connected*"
        
        if ($isConnected) {
            Write-Log "✅ Wi-Fi reconnected to $WifiName successfully"
            return $true
        } else {
            Write-Log "❌ Failed to reconnect to Wi-Fi: $WifiName"
            return $false
        }
    } catch {
        Write-Log "❌ Exception during Wi-Fi reconnect: $($_.Exception.Message)"
        return $false
    }
}

function Test-WarpConnection {
    try {
        $status = & warp-cli status 2>&1
        Write-Log "Warp status check: $status"
        if ($status -like "*Connected*") {
            return "Connected"
        } elseif ($status -like "*Unable to perform happy eyeballs*") {
            Write-Log "Warp is in a bad state: Happy Eyeballs error."
            return "HappyEyeballsError"
        } else {
            return "Disconnected"
        }
    } catch {
        Write-Log "❌ Failed to check Warp status: $($_.Exception.Message)"
        return "Disconnected"
    }
}

function Set-WarpDohMode {
    Write-Log "Setting Warp to DNS-over-HTTPS mode for better stability."
    try {
        & warp-cli set-mode doh 2>&1 | Out-Null
        Write-Log "✅ Warp mode set to DNS-over-HTTPS."
    } catch {
        Write-Log "❌ Failed to set Warp mode: $($_.Exception.Message)"
    }
}

function Connect-Warp {
    param ([int]$MaxAttempts = $maxRetries)
    
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        Write-Log "Attempt $attempt of $MaxAttempts to connect Warp..."
        
        try {
            # Check current status
            $currentStatus = & warp-cli status 2>&1
            Write-Log "Current Warp status: $currentStatus"
            
            # Handle different states
            if ($currentStatus -like "*Connecting*" -or $currentStatus -like "*Unable*") {
                Write-Log "Warp is in unstable state. Forcing disconnect..."
                & warp-cli disconnect 2>&1 | Out-Null
                Start-Sleep -Seconds 3
            }
            
            # Attempt connection
            $connectResult = & warp-cli connect 2>&1
            Write-Log "Connect command result: $connectResult"
            
            # Wait and verify
            Start-Sleep -Seconds 5
            
            if (Test-WarpConnection) {
                Write-Log "✅ Warp connected successfully on attempt $attempt"
                return $true
            } else {
                Write-Log "❌ Warp connection failed on attempt $attempt"
                if ($attempt -lt $MaxAttempts) {
                    Write-Log "Retrying in 10 seconds..."
                    Start-Sleep -Seconds 10
                }
            }
        } catch {
            Write-Log "❌ Exception during Warp connect attempt $attempt : $($_.Exception.Message)"
        }
    }
    
    Write-Log "❌ Failed to connect Warp after $MaxAttempts attempts"
    return $false
}

# Initialize script
Write-Log "🚀 Starting Warp monitoring script..."
Write-Log "Configuration: WiFi=$wifiName, MaxRetries=$maxRetries, RetryDelay=$retryDelay seconds"
Set-WarpDohMode

$consecutiveFailures = 0

# Main monitoring loop
while ($true) {
    try {
        # Check raw Warp status for Happy Eyeballs error and restart Wi-Fi if detected
        $rawStatus = & warp-cli status 2>&1
        if ($rawStatus -like "*Failed to perform happy eyeballs*") {
            Write-Log "🔄 Detected Happy Eyeballs error from warp-cli status. Reconnecting Wi-Fi..."
            Restart-NetworkConnection -WifiName $wifiName
        }
        
        $connectionStatus = Test-WarpConnection
        if ($connectionStatus -eq "Connected") {
            Write-Log "✅ Warp is connected and working"
            $consecutiveFailures = 0
        } else {
            Write-Log "❌ Warp is not connected. Attempting to reconnect..."
            
            if ($connectionStatus -eq "HappyEyeballsError") {
                Write-Log "🔄 Happy Eyeballs error detected. Attempting network restart..."
                if (Restart-NetworkConnection -WifiName $wifiName) {
                    # Try Warp again after network restart
                    Start-Sleep -Seconds 10
                    if (Connect-Warp) {
                        Write-Log "✅ Warp connected after network restart"
                        $consecutiveFailures = 0
                    }
                }
            } else { # Disconnected
                if (Connect-Warp) {
                    Write-Log "✅ Warp reconnection successful"
                    $consecutiveFailures = 0
                } else {
                    Write-Log "❌ Warp reconnection failed"
                    $consecutiveFailures++
                    
                    # If Warp keeps failing, try restarting network
                    if ($consecutiveFailures -ge 3) {
                        Write-Log "🔄 Multiple Warp failures detected. Attempting network restart..."
                        if (Restart-NetworkConnection -WifiName $wifiName) {
                            # Try Warp again after network restart
                            Start-Sleep -Seconds 10
                            if (Connect-Warp) {
                                Write-Log "✅ Warp connected after network restart"
                                $consecutiveFailures = 0
                            }
                        }
                    }
                }
            }
        }
    } catch {
        Write-Log "❌ Unexpected error in main loop: $($_.Exception.Message)"
        $consecutiveFailures++
    }
    
    # Implement exponential backoff for repeated failures
    if ($consecutiveFailures -ge $maxRetries) {
        $backoffTime = [Math]::Min($retryDelay * [Math]::Pow(2, $consecutiveFailures - $maxRetries), 300)
        Write-Log "⏸️ Too many consecutive failures ($consecutiveFailures). Backing off for $backoffTime seconds..."
        Start-Sleep -Seconds $backoffTime
        $consecutiveFailures = 0  # Reset after backoff
    } else {
        Write-Log "⏱️ Sleeping for $statusCheckInterval seconds before next check..."
        Start-Sleep -Seconds $statusCheckInterval
    }
}