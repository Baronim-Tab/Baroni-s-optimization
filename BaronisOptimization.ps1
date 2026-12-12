#Requires -Version 5.1
<#
    Baroni's optimization
    Otimizador de PC para Windows 10/11 (interface em português).

    - Limpeza (temporários, lixeira, caches)
    - Remoção de apps de fábrica (com chaves liga/desliga e confirmação)
    - Ajustes de jogos e desempenho, privacidade, serviços e Windows Update
    - Ponto de restauração automático antes das alterações
    - Cada ajuste guarda os valores originais e pode ser desfeito (desligue a chave e clique em Aplicar)

    Execute com o "Iniciar.bat" (pede permissão de administrador automaticamente).
#>

$ErrorActionPreference = 'Continue'
$AppName    = "Baroni's optimization"
$AppVersion = '1.0.0'

# ---------------------------------------------------------------------------
# Administrador
# ---------------------------------------------------------------------------
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    if ($PSCommandPath) {
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    } else {
        [System.Windows.MessageBox]::Show("Execute o $AppName como administrador.", $AppName, 'OK', 'Warning') | Out-Null
    }
    exit
}

# ---------------------------------------------------------------------------
# Pastas, log e estado (backup dos valores originais)
# ---------------------------------------------------------------------------
$DataDir       = Join-Path $env:ProgramData 'BaronisOptimization'
$TaskBackupDir = Join-Path $DataDir 'tarefas-removidas'
$StateFile     = Join-Path $DataDir 'estado.json'
$LogFile       = Join-Path $DataDir ('log-{0:yyyy-MM-dd}.txt' -f (Get-Date))
New-Item -ItemType Directory -Path $DataDir, $TaskBackupDir -Force | Out-Null

$script:Undo             = @{}
$script:Applied          = New-Object System.Collections.ArrayList
$script:CurrentTweak     = $null
$script:RestorePointDone = $false
$script:LogBox           = $null
$script:Window           = $null

function Update-UI {
    if ($script:Window) {
        $script:Window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Background)
    }
}

function Write-Log([string]$Message) {
    $line = '[{0:HH:mm:ss}] {1}' -f (Get-Date), $Message
    if ($script:LogBox) {
        $script:LogBox.AppendText($line + "`r`n")
        $script:LogBox.ScrollToEnd()
    }
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 -ErrorAction Stop } catch {}
    Update-UI
}

function Load-State {
    if (-not (Test-Path -LiteralPath $StateFile)) { return }
    try {
        $j = Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($id in @($j.applied)) { if ($id) { [void]$script:Applied.Add([string]$id) } }
        if ($j.undo) {
            foreach ($p in $j.undo.PSObject.Properties) {
                $list = New-Object System.Collections.ArrayList
                foreach ($r in @($p.Value)) { if ($r) { [void]$list.Add($r) } }
                $script:Undo[$p.Name] = $list
            }
        }
    } catch {
        Write-Log "Aviso: não foi possível ler o arquivo de estado ($($_.Exception.Message))."
    }
}

function Save-State {
    $obj = [ordered]@{ app = $AppName; version = $AppVersion; applied = @($script:Applied); undo = $script:Undo }
    $obj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $StateFile -Encoding UTF8
}

function Test-Applied([string]$Id) { return $script:Applied.Contains($Id) }

Load-State

# ---------------------------------------------------------------------------
# Helpers com registro de "desfazer"
# ---------------------------------------------------------------------------
function Get-UndoList {
    if (-not $script:Undo.ContainsKey($script:CurrentTweak)) {
        $script:Undo[$script:CurrentTweak] = New-Object System.Collections.ArrayList
    }
    return ,$script:Undo[$script:CurrentTweak]
}

function Test-Recorded([string]$Key) {
    foreach ($r in (Get-UndoList)) { if ($r.key -eq $Key) { return $true } }
    return $false
}

function Add-Undo([hashtable]$Record) {
    $list = Get-UndoList
    [void]$list.Add([pscustomobject]$Record)
}

function Set-Reg {
    param([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord')
    $key = "reg|$Path|$Name"
    if (-not (Test-Recorded $key)) {
        $existed = $false; $old = $null; $oldKind = $null
        if (Test-Path -LiteralPath $Path) {
            $item = Get-Item -LiteralPath $Path
            if ($item.GetValueNames() -contains $Name) {
                $existed = $true
                $old     = $item.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
                $oldKind = $item.GetValueKind($Name).ToString()
                if ($old -is [byte[]]) { $old = [Convert]::ToBase64String($old) }
            }
        }
        Add-Undo @{ key = $key; type = 'reg'; path = $Path; name = $Name; existed = $existed; value = $old; kind = $oldKind }
    }
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null
}

function Set-ServiceStartup {
    param([string]$Name, [ValidateSet('Disabled', 'Manual', 'Automatic')][string]$Mode = 'Disabled')
    $k = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
    if (-not (Test-Path -LiteralPath $k)) { Write-Log "    - serviço '$Name' não existe neste PC (ignorado)"; return }
    $key = "svc|$Name"
    if (-not (Test-Recorded $key)) {
        $p = Get-ItemProperty -LiteralPath $k
        $s = Get-Service -Name $Name -ErrorAction SilentlyContinue
        Add-Undo @{ key = $key; type = 'svc'; name = $Name; start = $p.Start; delayed = $p.DelayedAutostart
                    status = $(if ($s) { $s.Status.ToString() } else { $null }) }
    }
    if ($Mode -eq 'Disabled') { Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue }
    $val = @{ Automatic = 2; Manual = 3; Disabled = 4 }[$Mode]
    try {
        Set-Service -Name $Name -StartupType $Mode -ErrorAction Stop
    } catch {
        try { Set-ItemProperty -LiteralPath $k -Name Start -Value $val -ErrorAction Stop }
        catch { Write-Log "    ! o Windows não permitiu alterar o serviço '$Name'"; return }
    }
    $txt = @{ Automatic = 'automático'; Manual = 'manual'; Disabled = 'desativado' }[$Mode]
    Write-Log "    ✓ serviço $Name → $txt"
}

function Disable-TaskObject($Task) {
    if (-not $Task) { return }
    $key = "task|$($Task.TaskPath)$($Task.TaskName)"
    if (-not (Test-Recorded $key)) {
        Add-Undo @{ key = $key; type = 'task'; path = $Task.TaskPath; name = $Task.TaskName; enabled = ($Task.State -ne 'Disabled') }
    }
    try {
        Disable-ScheduledTask -TaskPath $Task.TaskPath -TaskName $Task.TaskName -ErrorAction Stop | Out-Null
        Write-Log "    ✓ tarefa desativada: $($Task.TaskPath)$($Task.TaskName)"
    } catch {
        Write-Log "    ! o Windows não permitiu desativar a tarefa $($Task.TaskName)"
    }
}

function Disable-TaskByName([string]$Path, [string]$Name) {
    $t = Get-ScheduledTask -TaskPath $Path -TaskName $Name -ErrorAction SilentlyContinue
    foreach ($x in @($t)) { Disable-TaskObject $x }
}

function Remove-TaskWithBackup($Task) {
    $safe = ("$($Task.TaskPath)$($Task.TaskName)" -replace '[\\/:*?"<>|]', '_').Trim('_')
    $file = Join-Path $TaskBackupDir "$safe.xml"
    try {
        $xml = Export-ScheduledTask -TaskPath $Task.TaskPath -TaskName $Task.TaskName -ErrorAction Stop
        Set-Content -LiteralPath $file -Value $xml -Encoding Unicode
        Add-Undo @{ key = "deltask|$($Task.TaskPath)$($Task.TaskName)"; type = 'deltask'; path = $Task.TaskPath; name = $Task.TaskName; file = $file }
        Unregister-ScheduledTask -TaskPath $Task.TaskPath -TaskName $Task.TaskName -Confirm:$false -ErrorAction Stop
        Write-Log "    ✓ tarefa apagada (cópia salva): $($Task.TaskName)"
    } catch {
        Write-Log "    ! não foi possível apagar a tarefa $($Task.TaskName): $($_.Exception.Message)"
    }
}

function Get-ActivePowerPlan {
    $out = (powercfg /getactivescheme) | Out-String
    return [regex]::Match($out, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}').Value
}

function Set-PowerPlan([string]$BaseGuid, [string]$Label) {
    if (-not (Test-Recorded 'power')) { Add-Undo @{ key = 'power'; type = 'power'; guid = (Get-ActivePowerPlan) } }
    $list = (powercfg /list) | Out-String
    $target = $null
    if ($list -match [regex]::Escape($BaseGuid)) {
        $target = $BaseGuid
    } else {
        $dup = (powercfg -duplicatescheme $BaseGuid) | Out-String
        $target = [regex]::Match($dup, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}').Value
    }
    if (-not $target) { throw "este PC não oferece o plano '$Label'" }
    powercfg /setactive $target | Out-Null
    Write-Log "    ✓ plano de energia ativo: $Label"
}

function Stop-ProcessesLike([string[]]$Patterns) {
    foreach ($pat in $Patterns) {
        Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Name -like $pat } | ForEach-Object {
            try { Stop-Process -Id $_.Id -Force -ErrorAction Stop; Write-Log "    ✓ processo encerrado: $($_.Name)" } catch {}
        }
    }
}

function Get-ServicesLike([string]$Pattern) {
    return @(Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -like $Pattern -or $_.DisplayName -like $Pattern })
}

# ---- Inicialização (StartupApproved, o mesmo que o Gerenciador de Tarefas usa)
$ApprovedBase = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'

function Test-StartupEnabled([string]$Approved, [string]$Name) {
    if (-not (Test-Path -LiteralPath $Approved)) { return $true }
    $v = (Get-Item -LiteralPath $Approved).GetValue($Name, $null)
    if ($v -is [byte[]] -and $v.Length -gt 0) { return (($v[0] -band 1) -eq 0) }
    return $true
}

function Get-StartupBytes([bool]$Enabled) {
    if ($Enabled) { return [byte[]](2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) }
    $ft = [BitConverter]::GetBytes([DateTime]::Now.ToFileTime())
    return [byte[]](@(3, 0, 0, 0) + $ft)
}

function Get-StartupEntries {
    $res = New-Object System.Collections.ArrayList
    $regSources = @(
        @{ Src = 'Usuário';                 Run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run';             Appr = "HKCU:\$ApprovedBase\Run" },
        @{ Src = 'Todos os usuários';       Run = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run';             Appr = "HKLM:\$ApprovedBase\Run" },
        @{ Src = 'Todos os usuários (32 bits)'; Run = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Appr = "HKLM:\$ApprovedBase\Run32" }
    )
    foreach ($s in $regSources) {
        if (-not (Test-Path -LiteralPath $s.Run)) { continue }
        $k = Get-Item -LiteralPath $s.Run
        foreach ($n in $k.GetValueNames()) {
            if (-not $n) { continue }
            [void]$res.Add([pscustomobject]@{ Name = $n; Command = [string]$k.GetValue($n); Source = $s.Src
                                               Approved = $s.Appr; Enabled = (Test-StartupEnabled $s.Appr $n) })
        }
    }
    $folderSources = @(
        @{ Src = 'Pasta Inicializar (usuário)'; Dir = [Environment]::GetFolderPath('Startup');       Appr = "HKCU:\$ApprovedBase\StartupFolder" },
        @{ Src = 'Pasta Inicializar (todos)';   Dir = [Environment]::GetFolderPath('CommonStartup'); Appr = "HKLM:\$ApprovedBase\StartupFolder" }
    )
    foreach ($s in $folderSources) {
        if (-not $s.Dir -or -not (Test-Path -LiteralPath $s.Dir)) { continue }
        foreach ($f in Get-ChildItem -LiteralPath $s.Dir -File -Force -ErrorAction SilentlyContinue) {
            if ($f.Name -eq 'desktop.ini') { continue }
            [void]$res.Add([pscustomobject]@{ Name = $f.Name; Command = $f.FullName; Source = $s.Src
                                               Approved = $s.Appr; Enabled = (Test-StartupEnabled $s.Appr $f.Name) })
        }
    }
    return $res
}

function Disable-StartupLike([string]$Pattern) {
    foreach ($e in Get-StartupEntries) {
        if (($e.Name -like $Pattern -or $e.Command -like $Pattern) -and $e.Enabled) {
            Set-Reg -Path $e.Approved -Name $e.Name -Value (Get-StartupBytes $false) -Type Binary
            Write-Log "    ✓ removido da inicialização: $($e.Name)"
        }
    }
}

# ---- Desfazer
function Undo-Record($r) {
    switch ($r.type) {
        'reg' {
            if ($r.existed) {
                if (-not (Test-Path -LiteralPath $r.path)) { New-Item -Path $r.path -Force | Out-Null }
                $v = $r.value
                switch ($r.kind) {
                    'Binary'      { $v = [Convert]::FromBase64String([string]$r.value) }
                    'MultiString' { $v = [string[]]@($r.value) }
                    'DWord'       { $v = [int]$r.value }
                    'QWord'       { $v = [long]$r.value }
                }
                New-ItemProperty -LiteralPath $r.path -Name $r.name -Value $v -PropertyType $r.kind -Force | Out-Null
            } else {
                Remove-ItemProperty -LiteralPath $r.path -Name $r.name -ErrorAction SilentlyContinue
            }
        }
        'svc' {
            $k = "HKLM:\SYSTEM\CurrentControlSet\Services\$($r.name)"
            if (-not (Test-Path -LiteralPath $k)) { return }
            $mode = switch ([int]$r.start) { 2 { 'Automatic' } 3 { 'Manual' } 4 { 'Disabled' } default { $null } }
            if ($mode) { try { Set-Service -Name $r.name -StartupType $mode -ErrorAction Stop } catch {} }
            Set-ItemProperty -LiteralPath $k -Name Start -Value ([int]$r.start) -ErrorAction SilentlyContinue
            if ($null -ne $r.delayed) { Set-ItemProperty -LiteralPath $k -Name DelayedAutostart -Value ([int]$r.delayed) -ErrorAction SilentlyContinue }
            if ($r.status -eq 'Running') { Start-Service -Name $r.name -ErrorAction SilentlyContinue }
            Write-Log "    ↺ serviço restaurado: $($r.name)"
        }
        'task' {
            if ($r.enabled) {
                Enable-ScheduledTask -TaskPath $r.path -TaskName $r.name -ErrorAction SilentlyContinue | Out-Null
                Write-Log "    ↺ tarefa reativada: $($r.name)"
            }
        }
        'deltask' {
            if (Test-Path -LiteralPath $r.file) {
                $xml = Get-Content -LiteralPath $r.file -Raw
                Register-ScheduledTask -Xml $xml -TaskPath $r.path -TaskName $r.name -Force -ErrorAction Stop | Out-Null
                Write-Log "    ↺ tarefa recriada: $($r.name)"
            }
        }
        'power' {
            if ($r.guid) { powercfg /setactive $r.guid | Out-Null; Write-Log '    ↺ plano de energia anterior restaurado' }
        }
    }
}

function Undo-Tweak([string]$Id) {
    $list = $script:Undo[$Id]
    if ($list) {
        for ($i = $list.Count - 1; $i -ge 0; $i--) {
            try { Undo-Record $list[$i] } catch { Write-Log "    ! aviso ao desfazer: $($_.Exception.Message)" }
        }
    }
    $script:Undo.Remove($Id)
    $script:Applied.Remove($Id)
    Save-State
}

# ---------------------------------------------------------------------------
# Ponto de restauração
# ---------------------------------------------------------------------------
function Wait-ProcessUI($Proc) {
    $null = $Proc.Handle   # garante que o ExitCode fique disponível
    while (-not $Proc.HasExited) { Start-Sleep -Milliseconds 250; Update-UI }
    return $Proc.ExitCode
}

function New-RestorePoint([switch]$Force) {
    if ($script:RestorePointDone -and -not $Force) { return $true }
    Write-Log 'Criando ponto de restauração do sistema (pode levar até 1 minuto)...'
    $rk = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
    $prev = (Get-ItemProperty -LiteralPath $rk -Name SystemRestorePointCreationFrequency -ErrorAction SilentlyContinue).SystemRestorePointCreationFrequency
    try {
        Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue
        # Permite criar mais de um ponto em 24 h (o Windows bloqueia por padrão)
        New-ItemProperty -LiteralPath $rk -Name SystemRestorePointCreationFrequency -Value 0 -PropertyType DWord -Force | Out-Null
        $desc = "$AppName - antes das alterações"
        $cmd  = "try { Checkpoint-Computer -Description '$($desc -replace "'", "''")' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop; exit 0 } catch { exit 1 }"
        $enc  = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))
        $p = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $enc) -WindowStyle Hidden -PassThru
        $code = Wait-ProcessUI $p
        if ($code -ne 0) { throw 'o Windows recusou criar o ponto (a Proteção do Sistema pode estar desligada)' }
        $script:RestorePointDone = $true
        Write-Log '✓ Ponto de restauração criado.'
        return $true
    } catch {
        Write-Log "! Ponto de restauração não criado: $($_.Exception.Message)"
        return (Ask "Não foi possível criar o ponto de restauração.`n`n$($_.Exception.Message)`n`nDeseja continuar mesmo assim? (As alterações ainda podem ser desfeitas pelo próprio app.)" 'Warning')
    } finally {
        if ($null -ne $prev) { New-ItemProperty -LiteralPath $rk -Name SystemRestorePointCreationFrequency -Value $prev -PropertyType DWord -Force | Out-Null }
        else { Remove-ItemProperty -LiteralPath $rk -Name SystemRestorePointCreationFrequency -ErrorAction SilentlyContinue }
    }
}

# ---------------------------------------------------------------------------
# Lista de ajustes (cada um é uma chave na interface)
# ---------------------------------------------------------------------------
$CDM = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
$ADV = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'

$Tweaks = @(
    # ======================= JOGOS E DESEMPENHO =======================
    [pscustomobject]@{ Id = 'gamedvr'; Category = 'Jogos e desempenho'; Recommended = $true
        Name = 'Desligar gravação em segundo plano (Game Bar)'
        Desc = 'Desativa o Game DVR / captura em segundo plano do Windows, que consome GPU e disco durante os jogos.'
        Apply = {
            Set-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0
            Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0
            Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'HistoricalCaptureEnabled' 0
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0
        } },
    [pscustomobject]@{ Id = 'nvoverlay'; Category = 'Jogos e desempenho'; Recommended = $true
        Name = 'Desligar sobreposição NVIDIA e Instant Replay'
        Desc = 'Encerra a sobreposição (Alt+Z) e desativa o serviço "NVIDIA LocalSystem Container", que mantém a gravação Instant Replay. O painel de controle e o driver NVIDIA continuam funcionando.'
        Detect = { if (-not (Test-Path 'HKLM:\SYSTEM\CurrentControlSet\Services\NvContainerLocalSystem')) { 'Serviço não encontrado neste PC (sem GeForce Experience / NVIDIA app)' } }
        Apply = {
            Stop-ProcessesLike @('NVIDIA Overlay', 'NVIDIA Share', 'nvsphelper*')
            Set-ServiceStartup 'NvContainerLocalSystem' 'Disabled'
        } },
    [pscustomobject]@{ Id = 'hags'; Category = 'Jogos e desempenho'; Recommended = $true
        Name = 'Ativar agendamento de GPU acelerado por hardware'
        Desc = 'Reduz a latência em jogos em placas compatíveis (NVIDIA GTX 10xx+ / AMD RX 5000+). Vale após reiniciar.'
        Apply = { Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode' 2 } },
    [pscustomobject]@{ Id = 'powerplan'; Category = 'Jogos e desempenho'; Recommended = $true
        Name = 'Plano de energia: Alto desempenho'
        Desc = 'Mantém o processador sempre pronto para o máximo desempenho. Em notebooks gasta mais bateria.'
        Apply = { Set-PowerPlan '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' 'Alto desempenho' } },
    [pscustomobject]@{ Id = 'gamemode'; Category = 'Jogos e desempenho'; Recommended = $true
        Name = 'Ativar o Modo de Jogo do Windows'
        Desc = 'Dá prioridade ao jogo aberto e evita que o Windows Update instale drivers ou reinicie durante a partida.'
        Apply = {
            Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled' 1
            Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'AllowAutoGameMode' 1
        } },
    [pscustomobject]@{ Id = 'mmcss'; Category = 'Jogos e desempenho'; Recommended = $true
        Name = 'Prioridade de CPU/GPU para jogos'
        Desc = 'Ajusta o agendador multimídia do Windows: mais prioridade para jogos e sem limitação de rede durante reprodução de mídia.'
        Apply = {
            $sp = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
            Set-Reg $sp 'SystemResponsiveness' 10
            Set-Reg $sp 'NetworkThrottlingIndex' -1   # 0xFFFFFFFF
            $g = "$sp\Tasks\Games"
            Set-Reg $g 'GPU Priority' 8
            Set-Reg $g 'Priority' 6
            Set-Reg $g 'Scheduling Category' 'High' 'String'
            Set-Reg $g 'SFIO Priority' 'High' 'String'
        } },
    [pscustomobject]@{ Id = 'mouseaccel'; Category = 'Jogos e desempenho'; Recommended = $false
        Name = 'Desligar aceleração do mouse'
        Desc = 'Desativa "Aumentar precisão do ponteiro" para mira 1:1 em jogos. Vale após sair e entrar na conta.'
        Apply = {
            Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseSpeed' '0' 'String'
            Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold1' '0' 'String'
            Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold2' '0' 'String'
        } },
    [pscustomobject]@{ Id = 'visualfx'; Category = 'Jogos e desempenho'; Recommended = $false
        Name = 'Efeitos visuais para desempenho'
        Desc = 'Desliga animações e transparência do Windows. Ajuda PCs mais fracos; o visual fica mais simples.'
        Apply = {
            Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting' 2
            Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0
        } },

    # ======================= PRIVACIDADE E ANÚNCIOS =======================
    [pscustomobject]@{ Id = 'ads'; Category = 'Privacidade e anúncios'; Recommended = $true
        Name = 'Desligar anúncios e apps sugeridos'
        Desc = 'Impede o Windows de instalar apps patrocinados sozinho e remove sugestões no Iniciar, Configurações, Explorador e tela de bloqueio. Desliga o ID de publicidade.'
        Apply = {
            foreach ($n in 'SilentInstalledAppsEnabled', 'SystemPaneSuggestionsEnabled', 'SoftLandingEnabled', 'SubscribedContentEnabled',
                           'OemPreInstalledAppsEnabled', 'PreInstalledAppsEnabled', 'PreInstalledAppsEverEnabled', 'FeatureManagementEnabled',
                           'RotatingLockScreenOverlayEnabled', 'SubscribedContent-310093Enabled', 'SubscribedContent-338387Enabled',
                           'SubscribedContent-338388Enabled', 'SubscribedContent-338389Enabled', 'SubscribedContent-353694Enabled',
                           'SubscribedContent-353696Enabled', 'SubscribedContent-353698Enabled', 'SubscribedContent-88000326Enabled') {
                Set-Reg $CDM $n 0
            }
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures' 1
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableConsumerAccountStateContent' 1
            Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo' 'DisabledByGroupPolicy' 1
            Set-Reg $ADV 'ShowSyncProviderNotifications' 0
            Set-Reg $ADV 'Start_IrisRecommendations' 0
            Set-Reg $ADV 'Start_AccountNotifications' 0
            Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement' 'ScoobeSystemSettingEnabled' 0
        } },
    [pscustomobject]@{ Id = 'telemetry'; Category = 'Privacidade e anúncios'; Recommended = $true
        Name = 'Zerar telemetria e tarefas de coleta'
        Desc = 'Coloca a telemetria no mínimo, desliga pedidos de feedback e desativa as tarefas agendadas que coletam e enviam dados de uso.'
        Apply = {
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0
            Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection' 'AllowTelemetry' 0
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'DoNotShowFeedbackNotifications' 1
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowDeviceNameInTelemetry' 0
            Set-Reg 'HKCU:\Software\Microsoft\Siuf\Rules' 'NumberOfSIUFInPeriod' 0
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\SQMClient\Windows' 'CEIPEnable' 0
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppCompat' 'AITEnable' 0
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting' 'Disabled' 1
            $tasks = @(
                @('\Microsoft\Windows\Application Experience\', 'Microsoft Compatibility Appraiser'),
                @('\Microsoft\Windows\Application Experience\', 'ProgramDataUpdater'),
                @('\Microsoft\Windows\Application Experience\', 'PcaPatchDbTask'),
                @('\Microsoft\Windows\Application Experience\', 'MareBackup'),
                @('\Microsoft\Windows\Customer Experience Improvement Program\', 'Consolidator'),
                @('\Microsoft\Windows\Customer Experience Improvement Program\', 'UsbCeip'),
                @('\Microsoft\Windows\Customer Experience Improvement Program\', 'KernelCeipTask'),
                @('\Microsoft\Windows\Autochk\', 'Proxy'),
                @('\Microsoft\Windows\DiskDiagnostic\', 'Microsoft-Windows-DiskDiagnosticDataCollector'),
                @('\Microsoft\Windows\Feedback\Siuf\', 'DmClient'),
                @('\Microsoft\Windows\Feedback\Siuf\', 'DmClientOnScenarioDownload'),
                @('\Microsoft\Windows\Windows Error Reporting\', 'QueueReporting'),
                @('\Microsoft\Windows\CloudExperienceHost\', 'CreateObjectTask'),
                @('\Microsoft\Windows\DiskFootprint\', 'Diagnostics')
            )
            foreach ($t in $tasks) { Disable-TaskByName $t[0] $t[1] }
        } },
    [pscustomobject]@{ Id = 'tailored'; Category = 'Privacidade e anúncios'; Recommended = $true
        Name = 'Desligar experiências personalizadas'
        Desc = 'Impede a Microsoft de usar seus dados de diagnóstico para mostrar dicas, anúncios e recomendações personalizadas.'
        Apply = {
            Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 0
            Set-Reg 'HKCU:\Software\Policies\Microsoft\Windows\CloudContent' 'DisableTailoredExperiencesWithDiagnosticData' 1
        } },
    [pscustomobject]@{ Id = 'activity'; Category = 'Privacidade e anúncios'; Recommended = $true
        Name = 'Desligar histórico de atividades'
        Desc = 'O Windows deixa de registrar e enviar os apps, arquivos e sites que você usa.'
        Apply = {
            $s = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'
            Set-Reg $s 'EnableActivityFeed' 0
            Set-Reg $s 'PublishUserActivities' 0
            Set-Reg $s 'UploadUserActivities' 0
        } },
    [pscustomobject]@{ Id = 'websearch'; Category = 'Privacidade e anúncios'; Recommended = $true
        Name = 'Desligar pesquisa na web (Bing) no Iniciar'
        Desc = 'A pesquisa do menu Iniciar mostra só arquivos e apps do PC, sem resultados do Bing. Fica mais rápida. Vale após reiniciar o Explorador/PC.'
        Apply = {
            Set-Reg 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 1
            Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BingSearchEnabled' 0
            Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'CortanaConsent' 0
            $ws = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search'
            Set-Reg $ws 'DisableWebSearch' 1
            Set-Reg $ws 'ConnectedSearchUseWeb' 0
            Set-Reg $ws 'AllowCortana' 0
        } },
    [pscustomobject]@{ Id = 'copilot'; Category = 'Privacidade e anúncios'; Recommended = $true
        Name = 'Desligar Copilot e Recall'
        Desc = 'Remove o botão do Copilot e bloqueia o Recall (capturas de tela automáticas da IA do Windows).'
        Apply = {
            Set-Reg 'HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1
            Set-Reg $ADV 'ShowCopilotButton' 0
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis' 1
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'AllowRecallEnablement' 0
        } },
    [pscustomobject]@{ Id = 'widgets'; Category = 'Privacidade e anúncios'; Recommended = $true
        Name = 'Desligar Widgets e notícias'
        Desc = 'Remove o painel de Widgets/notícias da barra de tarefas, que fica rodando em segundo plano.'
        Apply = {
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds' 'EnableFeeds' 0
        } },

    # ======================= SERVIÇOS =======================
    [pscustomobject]@{ Id = 'svc_search'; Category = 'Serviços'; Recommended = $true
        Name = 'Cortar Pesquisa do Windows (indexação)'
        Desc = 'Desativa o serviço WSearch, que indexa arquivos o tempo todo. A busca do Iniciar continua funcionando, mas fica mais lenta para procurar dentro de arquivos.'
        Apply = { Set-ServiceStartup 'WSearch' 'Disabled' } },
    [pscustomobject]@{ Id = 'svc_nvidia'; Category = 'Serviços'; Recommended = $true
        Name = 'Cortar serviços extras da NVIDIA'
        Desc = 'Desativa telemetria, FrameView e tarefas agendadas da NVIDIA (relatórios, atualizador de perfis). Não mexe no serviço do driver (NVDisplay.ContainerLocalSystem).'
        Detect = { if (-not (Get-ServicesLike 'Nv*') -and -not (Get-ServicesLike '*NVIDIA*')) { 'Nenhum serviço NVIDIA encontrado neste PC' } }
        Apply = {
            foreach ($s in 'NvTelemetryContainer', 'FvSvc') { if (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\$s") { Set-ServiceStartup $s 'Disabled' } }
            Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
                $_.TaskName -like 'NvTmRep*' -or $_.TaskName -like 'NvTmMon*' -or $_.TaskName -like 'NvProfileUpdater*' -or
                $_.TaskName -like 'NvDriverUpdateCheck*' -or $_.TaskName -like 'NvNodeLauncher*' -or $_.TaskName -like 'NVIDIA GeForce Experience SelfUpdate*' -or
                $_.TaskName -like 'NvBatteryBoostCheck*'
            } | ForEach-Object { Disable-TaskObject $_ }
        } },
    [pscustomobject]@{ Id = 'svc_akko'; Category = 'Serviços'; Recommended = $true
        Name = 'Cortar Akko (software do teclado)'
        Desc = 'Desativa serviços do Akko e tira o programa da inicialização. O teclado continua funcionando; abra o app do Akko manualmente quando quiser mudar RGB/macros.'
        Detect = { if (-not (Get-ServicesLike '*Akko*') -and -not (Get-StartupEntries | Where-Object { $_.Name -like '*Akko*' -or $_.Command -like '*Akko*' })) { 'Akko não encontrado neste PC' } }
        Apply = {
            foreach ($s in Get-ServicesLike '*Akko*') { Set-ServiceStartup $s.Name 'Disabled' }
            Disable-StartupLike '*Akko*'
            Stop-ProcessesLike @('*Akko*')
        } },
    [pscustomobject]@{ Id = 'svc_sync'; Category = 'Serviços'; Recommended = $true
        Name = 'Cortar sincronização'
        Desc = 'Desativa o serviço de sincronização (OneSyncSvc: e-mail, contatos, calendário) e a sincronização de configurações do Windows entre PCs.'
        Apply = {
            Set-ServiceStartup 'OneSyncSvc' 'Disabled'
            foreach ($s in @(Get-Service -Name 'OneSyncSvc_*' -ErrorAction SilentlyContinue)) { Set-ServiceStartup $s.Name 'Disabled' }
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\SettingSync' 'DisableSettingSync' 2
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\SettingSync' 'DisableSettingSyncUserOverride' 1
        } },
    [pscustomobject]@{ Id = 'svc_diag'; Category = 'Serviços'; Recommended = $true
        Name = 'Cortar serviços de diagnóstico'
        Desc = 'Desativa DiagTrack (telemetria), dmwappushservice, Relatório de Erros e os serviços de diagnóstico. O "Solucionar problemas" do Windows deixa de funcionar enquanto estiver desligado.'
        Apply = {
            foreach ($s in 'DiagTrack', 'dmwappushservice', 'diagnosticshub.standardcollector.service', 'WerSvc', 'DPS', 'WdiServiceHost', 'WdiSystemHost') {
                Set-ServiceStartup $s 'Disabled'
            }
        } },
    [pscustomobject]@{ Id = 'svc_radmin'; Category = 'Serviços'; Recommended = $true
        Name = 'Cortar Radmin VPN'
        Desc = 'Desativa o serviço do Radmin VPN e tira da inicialização. Para jogar em rede com ele, desligue esta chave e clique em Aplicar.'
        Detect = { if (-not (Get-ServicesLike '*Radmin*') -and -not (Test-Path 'HKLM:\SYSTEM\CurrentControlSet\Services\RvControlSvc')) { 'Radmin VPN não encontrado neste PC' } }
        Apply = {
            $names = @(Get-ServicesLike '*Radmin*' | ForEach-Object { $_.Name })
            if (Test-Path 'HKLM:\SYSTEM\CurrentControlSet\Services\RvControlSvc') { $names += 'RvControlSvc' }
            foreach ($n in ($names | Select-Object -Unique)) { Set-ServiceStartup $n 'Disabled' }
            Disable-StartupLike '*Radmin*'
            Stop-ProcessesLike @('RvRvpnGui*', '*Radmin*')
        } },
    [pscustomobject]@{ Id = 'onedrive_tasks'; Category = 'Serviços'; Recommended = $true
        Name = 'Apagar tarefas agendadas do OneDrive'
        Desc = 'Apaga as tarefas do Agendador (atualização, relatório e inicialização do OneDrive). Uma cópia de cada tarefa é guardada para poder recriar.'
        Apply = {
            $found = @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'OneDrive*' })
            if (-not $found) { Write-Log '    - nenhuma tarefa do OneDrive encontrada' }
            foreach ($t in $found) { Remove-TaskWithBackup $t }
        } },
    [pscustomobject]@{ Id = 'svc_misc'; Category = 'Serviços'; Recommended = $false
        Name = 'Cortar outros serviços pouco usados'
        Desc = 'Fax, Mapas baixados, Modo de demonstração de loja, Registro Remoto e Compartilhamento do Windows Media Player.'
        Apply = {
            foreach ($s in 'Fax', 'MapsBroker', 'RetailDemo', 'RemoteRegistry', 'WMPNetworkSvc') { Set-ServiceStartup $s 'Disabled' }
        } },

    # ======================= WINDOWS UPDATE =======================
    [pscustomobject]@{ Id = 'wu_block'; Category = 'Windows Update'; Recommended = $true
        Name = 'Bloquear atualização automática do Windows'
        Desc = 'O Windows não baixa nem instala atualizações sozinho e não reinicia o PC por conta própria. Você ainda pode atualizar manualmente em Configurações > Windows Update.'
        Detect = { if ((Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue).Caption -match 'Home') { 'Windows Home: a Microsoft pode ignorar parte desta política' } }
        Apply = {
            $au = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'
            Set-Reg $au 'NoAutoUpdate' 1
            Set-Reg $au 'AUOptions' 2
            Set-Reg $au 'NoAutoRebootWithLoggedOnUsers' 1
        } },
    [pscustomobject]@{ Id = 'wu_drivers'; Category = 'Windows Update'; Recommended = $true
        Name = 'Não deixar o Windows Update trocar drivers'
        Desc = 'Evita que o Windows substitua o driver da placa de vídeo (ex.: NVIDIA) por uma versão mais antiga.'
        Apply = {
            Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' 'ExcludeWUDriversInQualityUpdate' 1
            Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching' 'SearchOrderConfig' 0
        } },
    [pscustomobject]@{ Id = 'wu_p2p'; Category = 'Windows Update'; Recommended = $true
        Name = 'Não enviar atualizações para outros PCs (P2P)'
        Desc = 'Desliga a Otimização de Entrega, que usa sua internet para enviar atualizações a outros computadores (pode causar lag/ping alto).'
        Apply = { Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode' 0 } },
    [pscustomobject]@{ Id = 'wu_store'; Category = 'Windows Update'; Recommended = $false
        Name = 'Não atualizar apps da Microsoft Store sozinho'
        Desc = 'Os apps da Store só atualizam quando você abrir a Store e mandar atualizar.'
        Apply = { Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore' 'AutoDownload' 2 } }
)

# ---------------------------------------------------------------------------
# Apps de fábrica (bloatware)
# ---------------------------------------------------------------------------
# Nunca são listados nem removidos (componentes essenciais, WebView2, Store, login de jogos)
$ProtectedApps = @(
    '*WebView*', 'Microsoft.UI.Xaml*', 'Microsoft.VCLibs*', 'Microsoft.NET.*', 'Microsoft.WindowsAppRuntime*', 'Microsoft.WindowsStore',
    'Microsoft.StorePurchaseApp', 'Microsoft.DesktopAppInstaller', 'Microsoft.SecHealthUI', 'Microsoft.Services.Store.Engagement',
    'Microsoft.XboxIdentityProvider', 'Microsoft.GamingServices', 'Microsoft.Windows.*', 'Microsoft.AAD.BrokerPlugin', 'Microsoft.AccountsControl',
    'Microsoft.LockApp', 'Microsoft.Win32WebViewHost', 'Microsoft.WindowsTerminal', 'Microsoft.WindowsNotepad', 'Microsoft.WindowsCalculator',
    'Microsoft.Paint', 'Microsoft.ScreenSketch', 'Microsoft.Windows.Photos', '*Extension', 'Microsoft.HEVCVideoExtension', 'Microsoft.ApplicationCompatibilityEnhancements',
    'MicrosoftWindows.*', 'windows.*', 'Microsoft.MicrosoftEdge*', 'Microsoft.WidgetsPlatformRuntime', 'Microsoft.OneDriveSync', '*NVIDIA*', '*Realtek*', '*Intel*', '*AMD*',
    'MicrosoftCorporationII.WinAppRuntime*', 'Microsoft.WinAppRuntime*'
)

# Padrão, nome amigável, sugerido para remover?
$BloatDefs = @(
    @('Microsoft.BingNews', 'Microsoft Notícias', $true),
    @('Microsoft.News', 'Notícias', $true),
    @('Microsoft.BingWeather', 'Clima (MSN)', $true),
    @('Microsoft.BingSearch', 'Pesquisa do Bing', $true),
    @('Microsoft.GetHelp', 'Obter Ajuda', $true),
    @('Microsoft.Getstarted', 'Dicas', $true),
    @('Microsoft.MicrosoftSolitaireCollection', 'Microsoft Solitaire Collection', $true),
    @('Microsoft.MicrosoftOfficeHub', 'Microsoft 365 (Office)', $true),
    @('Microsoft.People', 'Pessoas', $true),
    @('Microsoft.WindowsFeedbackHub', 'Hub de Comentários', $true),
    @('Microsoft.WindowsMaps', 'Mapas', $true),
    @('Microsoft.ZuneVideo', 'Filmes e TV', $true),
    @('Microsoft.ZuneMusic', 'Media Player / Groove Música', $false),
    @('Clipchamp.Clipchamp', 'Clipchamp (editor de vídeo)', $true),
    @('MicrosoftTeams', 'Microsoft Teams (pessoal)', $true),
    @('MSTeams', 'Microsoft Teams', $true),
    @('Microsoft.Todos', 'Microsoft To Do', $true),
    @('Microsoft.PowerAutomateDesktop', 'Power Automate', $true),
    @('Microsoft.549981C3F5F10', 'Cortana', $true),
    @('microsoft.windowscommunicationsapps', 'Email e Calendário (antigo)', $true),
    @('Microsoft.OutlookForWindows', 'Outlook (novo)', $false),
    @('Microsoft.Copilot', 'Copilot', $true),
    @('Microsoft.Windows.DevHome', 'Dev Home', $true),
    @('Microsoft.MixedReality.Portal', 'Portal de Realidade Misturada', $true),
    @('Microsoft.SkypeApp', 'Skype', $true),
    @('Microsoft.Microsoft3DViewer', 'Visualizador 3D', $true),
    @('Microsoft.3DBuilder', '3D Builder', $true),
    @('Microsoft.Print3D', 'Print 3D', $true),
    @('Microsoft.MSPaint', 'Paint 3D', $true),
    @('Microsoft.Office.OneNote', 'OneNote (app da Store)', $false),
    @('Microsoft.WindowsAlarms', 'Relógio / Alarmes', $false),
    @('Microsoft.WindowsSoundRecorder', 'Gravador de Som', $false),
    @('Microsoft.YourPhone', 'Vincular ao Celular', $false),
    @('MicrosoftCorporationII.QuickAssist', 'Assistência Rápida', $false),
    @('MicrosoftCorporationII.MicrosoftFamily', 'Microsoft Family', $true),
    @('Microsoft.Wallet', 'Carteira', $true),
    @('Microsoft.Messaging', 'Mensagens', $true),
    @('Microsoft.OneConnect', 'Planos Móveis', $true),
    @('Microsoft.NetworkSpeedTest', 'Teste de Velocidade', $true),
    @('Microsoft.Whiteboard', 'Whiteboard', $false),
    @('Microsoft.XboxApp', 'Xbox Console Companion (antigo)', $true),
    @('Microsoft.GamingApp', 'App Xbox (necessário para Game Pass no PC)', $false),
    @('Microsoft.XboxGamingOverlay', 'Xbox Game Bar', $false),
    @('Microsoft.XboxGameOverlay', 'Xbox Game Overlay', $false),
    @('Microsoft.XboxSpeechToTextOverlay', 'Xbox Fala para Texto', $false),
    @('Microsoft.Xbox.TCUI', 'Xbox TCUI (alguns jogos usam)', $false),
    @('*SpotifyAB.SpotifyMusic*', 'Spotify', $false),
    @('*Disney*', 'Disney+', $true),
    @('*Netflix*', 'Netflix', $false),
    @('*TikTok*', 'TikTok', $true),
    @('*Facebook*', 'Facebook', $true),
    @('*Instagram*', 'Instagram', $true),
    @('*king.com*', 'Jogos da King (Candy Crush etc.)', $true),
    @('*AmazonVideo.PrimeVideo*', 'Prime Video', $true),
    @('*LinkedIn*', 'LinkedIn', $true),
    @('*Twitter*', 'X (Twitter)', $true),
    @('*Duolingo*', 'Duolingo', $true),
    @('*PicsArt*', 'PicsArt', $true),
    @('*ESPN*', 'ESPN', $true),
    @('*HiddenCity*', 'Hidden City', $true),
    @('*MarchofEmpires*', 'March of Empires', $true),
    @('*Asphalt8*', 'Asphalt 8', $true),
    @('*CaesarsSlots*', 'Caesars Slots', $true),
    @('*FarmVille*', 'FarmVille', $true),
    @('*BubbleWitch*', 'Bubble Witch', $true)
)

function Test-ProtectedApp([string]$Name) {
    if ($Name -eq 'Microsoft.Windows.DevHome') { return $false }
    foreach ($p in $ProtectedApps) { if ($Name -like $p) { return $true } }
    return $false
}

# ---------------------------------------------------------------------------
# Itens de limpeza
# ---------------------------------------------------------------------------
$CleanItems = @(
    [pscustomobject]@{ Id = 'usertemp'; Rec = $true; Name = 'Arquivos temporários do usuário'; Desc = 'Pasta %TEMP% (arquivos em uso são pulados).'
        Paths = { @($env:TEMP) } },
    [pscustomobject]@{ Id = 'wintemp'; Rec = $true; Name = 'Arquivos temporários do Windows'; Desc = 'C:\Windows\Temp'
        Paths = { @("$env:SystemRoot\Temp") } },
    [pscustomobject]@{ Id = 'recycle'; Rec = $true; Name = 'Lixeira'; Desc = 'Esvazia a lixeira de todas as unidades. Não dá para recuperar depois.'
        Special = 'recycle' },
    [pscustomobject]@{ Id = 'wucache'; Rec = $true; Name = 'Cache de downloads do Windows Update'; Desc = 'Arquivos de atualização já instalados (SoftwareDistribution\Download).'
        Paths = { @("$env:SystemRoot\SoftwareDistribution\Download") }
        Pre = { Stop-Service -Name wuauserv, bits -Force -ErrorAction SilentlyContinue }
        Post = { Start-Service -Name bits -ErrorAction SilentlyContinue } },
    [pscustomobject]@{ Id = 'docache'; Rec = $true; Name = 'Cache da Otimização de Entrega'; Desc = 'Atualizações guardadas para compartilhar com outros PCs.'
        Paths = { @("$env:SystemRoot\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache") }
        Pre = { try { Delete-DeliveryOptimizationCache -Force -ErrorAction Stop } catch {} } },
    [pscustomobject]@{ Id = 'thumbs'; Rec = $true; Name = 'Cache de miniaturas'; Desc = 'O Windows recria as miniaturas das pastas conforme você navega.'
        Paths = { @("$env:LOCALAPPDATA\Microsoft\Windows\Explorer\thumbcache_*.db") } },
    [pscustomobject]@{ Id = 'wer'; Rec = $true; Name = 'Relatórios de erro'; Desc = 'Relatórios antigos do Windows Error Reporting.'
        Paths = { @("$env:ProgramData\Microsoft\Windows\WER\ReportArchive", "$env:ProgramData\Microsoft\Windows\WER\ReportQueue", "$env:LOCALAPPDATA\Microsoft\Windows\WER") } },
    [pscustomobject]@{ Id = 'dumps'; Rec = $true; Name = 'Arquivos de despejo de memória'; Desc = 'Dumps gerados quando o PC ou um programa trava (podem ter vários GB).'
        Paths = { @("$env:SystemRoot\Minidump", "$env:SystemRoot\MEMORY.DMP", "$env:LOCALAPPDATA\CrashDumps") } },
    [pscustomobject]@{ Id = 'diagdata'; Rec = $true; Name = 'Dados de telemetria já coletados'; Desc = 'Logs de diagnóstico guardados pelo Windows para envio à Microsoft.'
        Paths = { @("$env:ProgramData\Microsoft\Diagnosis\ETLLogs") }
        Pre = { Stop-Service -Name DiagTrack -Force -ErrorAction SilentlyContinue } },
    [pscustomobject]@{ Id = 'shader'; Rec = $false; Name = 'Cache de shaders (DirectX / NVIDIA / AMD)'; Desc = 'Útil após atualizar o driver de vídeo. Os primeiros minutos de cada jogo podem ter leves travadas enquanto o cache é recriado.'
        Paths = { @("$env:LOCALAPPDATA\D3DSCache", "$env:LOCALAPPDATA\NVIDIA\DXCache", "$env:LOCALAPPDATA\NVIDIA\GLCache", "$env:LOCALAPPDATA\AMD\DxCache", "$env:LOCALAPPDATA\AMD\GLCache") } },
    [pscustomobject]@{ Id = 'dism'; Rec = $false; Name = 'Limpeza de componentes do Windows (DISM)'; Desc = 'Remove versões antigas de componentes do sistema. Pode levar de 5 a 20 minutos.'
        Special = 'dism' }
)

function Get-PathsSize([string[]]$Paths) {
    [long]$total = 0
    foreach ($p in $Paths) {
        foreach ($c in @(Get-ChildItem -Path $p -Force -ErrorAction SilentlyContinue)) {
            if ($c.PSIsContainer) {
                $s = (Get-ChildItem -LiteralPath $c.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
                if ($s) { $total += [long]$s }
            } else { $total += [long]$c.Length }
        }
        Update-UI
    }
    return $total
}

function Get-RecycleBinSize {
    [long]$total = 0
    foreach ($d in Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue) {
        $rb = Join-Path $d.Root '$Recycle.Bin'
        if (Test-Path -LiteralPath $rb) {
            $s = (Get-ChildItem -LiteralPath $rb -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
            if ($s) { $total += [long]$s }
        }
    }
    return $total
}

function Get-CleanSize($Item) {
    switch ($Item.Special) {
        'recycle' { return (Get-RecycleBinSize) }
        'dism'    { return -1 }
        default   { return (Get-PathsSize (& $Item.Paths)) }
    }
}

function Clear-Paths([string[]]$Paths) {
    foreach ($p in $Paths) {
        foreach ($c in @(Get-ChildItem -Path $p -Force -ErrorAction SilentlyContinue)) {
            try { Remove-Item -LiteralPath $c.FullName -Recurse -Force -ErrorAction Stop } catch {}
        }
        Update-UI
    }
}

function Format-Size([long]$Bytes) {
    if ($Bytes -lt 0) { return '—' }
    if ($Bytes -ge 1GB) { return '{0:N2} GB' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:N1} MB' -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return '{0:N0} KB' -f ($Bytes / 1KB) }
    return "$Bytes bytes"
}

# ---------------------------------------------------------------------------
# Interface (WPF)
# ---------------------------------------------------------------------------
[xml]$Xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Baroni's optimization" Width="1080" Height="760" MinWidth="860" MinHeight="600"
        WindowStartupLocation="CenterScreen" Background="#14171C" FontFamily="Segoe UI" FontSize="13">
  <Window.Resources>
    <Style x:Key="Switch" TargetType="CheckBox">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Grid Width="46" Height="24" Background="Transparent">
              <Border x:Name="Track" CornerRadius="12" Background="#4A5160"/>
              <Ellipse x:Name="Knob" Width="18" Height="18" Fill="White" HorizontalAlignment="Left" Margin="3,0,0,0"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Track" Property="Background" Value="#2E8BFF"/>
                <Setter TargetName="Knob" Property="HorizontalAlignment" Value="Right"/>
                <Setter TargetName="Knob" Property="Margin" Value="0,0,3,0"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="Background" Value="#2E8BFF"/>
      <Setter Property="Padding" Value="16,8"/>
      <Setter Property="Margin" Value="0,0,8,0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Opacity" Value="0.85"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Bd" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TabControl">
      <Setter Property="Background" Value="#1B1F26"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="0"/>
    </Style>
    <Style TargetType="TabItem">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabItem">
            <Border x:Name="Bd" Background="Transparent" Padding="14,9" Margin="0,0,2,0" CornerRadius="6,6,0,0" Cursor="Hand">
              <ContentPresenter ContentSource="Header" TextElement.Foreground="#C9D1D9" TextElement.FontSize="13"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Background" Value="#232833"/></Trigger>
              <Trigger Property="IsSelected" Value="True"><Setter TargetName="Bd" Property="Background" Value="#1B1F26"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Grid x:Name="Root" Margin="14">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="150"/>
    </Grid.RowDefinitions>
    <StackPanel Grid.Row="0" Margin="4,0,0,12">
      <TextBlock Text="Baroni's optimization" FontSize="26" FontWeight="Bold" Foreground="White"/>
      <TextBlock x:Name="SysInfo" Text="Lendo informações do PC..." Foreground="#8B949E" Margin="0,4,0,0" TextWrapping="Wrap"/>
    </StackPanel>
    <TabControl x:Name="Tabs" Grid.Row="1"/>
    <Border Grid.Row="2" Margin="0,10,0,0" Background="#0F1216" CornerRadius="6" Padding="2">
      <TextBox x:Name="LogBox" IsReadOnly="True" Background="Transparent" Foreground="#9DA7B3" BorderThickness="0"
               FontFamily="Consolas" FontSize="12" VerticalScrollBarVisibility="Auto" TextWrapping="Wrap"/>
    </Border>
  </Grid>
</Window>
"@

$script:Window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $Xaml))
$Window      = $script:Window
$Tabs        = $Window.FindName('Tabs')
$SysInfo     = $Window.FindName('SysInfo')
$script:Root = $Window.FindName('Root')
$script:LogBox = $Window.FindName('LogBox')
$SwitchStyle = $Window.FindResource('Switch')
$BrushConv   = New-Object System.Windows.Media.BrushConverter

function New-Brush([string]$Hex) { return $BrushConv.ConvertFromString($Hex) }
function New-Thickness($l, $t, $r, $b) { return New-Object System.Windows.Thickness($l, $t, $r, $b) }

function New-Text {
    param([string]$Text, [double]$Size = 13, [switch]$Bold, [string]$Color = '#E6EDF3')
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $Text; $t.FontSize = $Size; $t.TextWrapping = 'Wrap'
    $t.Foreground = New-Brush $Color
    if ($Bold) { $t.FontWeight = [System.Windows.FontWeights]::SemiBold }
    return $t
}

function New-Button([string]$Text, [string]$Color = '#2E8BFF') {
    $b = New-Object System.Windows.Controls.Button
    $b.Content = $Text; $b.Background = New-Brush $Color
    return $b
}

function Ask([string]$Text, [string]$Icon = 'Question') {
    return ([System.Windows.MessageBox]::Show($script:Window, $Text, $AppName, 'YesNo', $Icon) -eq 'Yes')
}
function Show-Info([string]$Text, [string]$Icon = 'Information') {
    [System.Windows.MessageBox]::Show($script:Window, $Text, $AppName, 'OK', $Icon) | Out-Null
}

function Set-Busy([bool]$Busy) {
    $script:Root.IsEnabled = -not $Busy
    $script:Window.Cursor = $(if ($Busy) { [System.Windows.Input.Cursors]::Wait } else { $null })
    Update-UI
}

function Invoke-Safe([scriptblock]$Block) {
    try { & $Block }
    catch { Write-Log "ERRO: $($_.Exception.Message)"; Show-Info "Ocorreu um erro:`n$($_.Exception.Message)" 'Error' }
    finally { Set-Busy $false }
}

# Linha com título, descrição e chave
function New-SwitchRow {
    param([string]$Title, [string]$Desc, [bool]$Checked, [string]$Badge, [string]$Note)
    $border = New-Object System.Windows.Controls.Border
    $border.Background = New-Brush '#232833'
    $border.CornerRadius = New-Object System.Windows.CornerRadius(8)
    $border.Padding = New-Thickness 14 10 14 10
    $border.Margin = New-Thickness 0 0 0 8

    $grid = New-Object System.Windows.Controls.Grid
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = New-Object System.Windows.GridLength(1, 'Star')
    $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = [System.Windows.GridLength]::Auto
    $grid.ColumnDefinitions.Add($c1); $grid.ColumnDefinitions.Add($c2)

    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Margin = New-Thickness 0 0 16 0
    $head = New-Object System.Windows.Controls.WrapPanel
    $head.Children.Add((New-Text $Title 14 -Bold)) | Out-Null
    if ($Badge) {
        $bd = New-Object System.Windows.Controls.Border
        $bd.Background = New-Brush '#1F3A5F'; $bd.CornerRadius = New-Object System.Windows.CornerRadius(4)
        $bd.Padding = New-Thickness 6 1 6 1; $bd.Margin = New-Thickness 8 1 0 0; $bd.VerticalAlignment = 'Center'
        $bd.Child = (New-Text $Badge 11 -Color '#79B8FF')
        $head.Children.Add($bd) | Out-Null
    }
    $status = New-Text '' 11 -Color '#3FB950'
    $status.Margin = New-Thickness 8 2 0 0
    $status.VerticalAlignment = 'Center'
    $head.Children.Add($status) | Out-Null
    $sp.Children.Add($head) | Out-Null
    if ($Desc) { $d = New-Text $Desc 12 -Color '#8B949E'; $d.Margin = New-Thickness 0 3 0 0; $sp.Children.Add($d) | Out-Null }
    if ($Note) { $n = New-Text "ⓘ $Note" 12 -Color '#D29922'; $n.Margin = New-Thickness 0 3 0 0; $sp.Children.Add($n) | Out-Null }
    [System.Windows.Controls.Grid]::SetColumn($sp, 0)

    $sw = New-Object System.Windows.Controls.CheckBox
    $sw.Style = $SwitchStyle
    $sw.IsChecked = $Checked
    $sw.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($sw, 1)

    $grid.Children.Add($sp) | Out-Null
    $grid.Children.Add($sw) | Out-Null
    $border.Child = $grid
    return [pscustomobject]@{ Row = $border; Switch = $sw; Status = $status }
}

# Página (aba) padrão: introdução, barra superior, lista com rolagem, rodapé e barra de botões
function New-Page([string]$Header, [string]$Intro) {
    $tab = New-Object System.Windows.Controls.TabItem
    $tab.Header = $Header
    $dock = New-Object System.Windows.Controls.DockPanel
    $dock.Margin = New-Thickness 16 14 16 14
    $dock.LastChildFill = $true

    $introTb = New-Text $Intro 13 -Color '#C9D1D9'
    $introTb.Margin = New-Thickness 0 0 0 10
    [System.Windows.Controls.DockPanel]::SetDock($introTb, 'Top')

    $top = New-Object System.Windows.Controls.WrapPanel
    $top.Margin = New-Thickness 0 0 0 10
    [System.Windows.Controls.DockPanel]::SetDock($top, 'Top')

    $bar = New-Object System.Windows.Controls.WrapPanel
    $bar.Margin = New-Thickness 0 10 0 0
    [System.Windows.Controls.DockPanel]::SetDock($bar, 'Bottom')

    $footer = New-Object System.Windows.Controls.StackPanel
    [System.Windows.Controls.DockPanel]::SetDock($footer, 'Bottom')

    $scroll = New-Object System.Windows.Controls.ScrollViewer
    $scroll.VerticalScrollBarVisibility = 'Auto'
    $list = New-Object System.Windows.Controls.StackPanel
    $list.Margin = New-Thickness 0 0 8 0
    $scroll.Content = $list

    foreach ($el in $introTb, $top, $bar, $footer, $scroll) { $dock.Children.Add($el) | Out-Null }
    $tab.Content = $dock
    $Tabs.Items.Add($tab) | Out-Null
    return [pscustomobject]@{ Tab = $tab; Top = $top; List = $list; Bar = $bar; Footer = $footer }
}

# ---------------------------------------------------------------------------
# Aba: Início
# ---------------------------------------------------------------------------
$HomePage = New-Page 'Início' "Bem-vindo ao $AppName. Cada ajuste é uma chave: ligue o que quiser e clique em ""Aplicar alterações"". Para desfazer, desligue a chave e aplique de novo. Antes da primeira alteração o app cria um ponto de restauração do Windows automaticamente."
$steps = @(
    '1. Limpeza — apaga temporários, lixeira e caches (mostra quanto espaço será liberado).',
    '2. Aplicativos — escolha nas chaves quais apps de fábrica remover. O app pergunta antes de desinstalar. WebView2 e componentes do sistema nunca aparecem.',
    '3. Jogos e desempenho / Privacidade / Serviços / Windows Update — ligue os ajustes desejados ("Recomendado" = sugerido).',
    '4. Inicialização — escolha quais programas abrem junto com o Windows.',
    '5. Restaurar — desfaz tudo que o app alterou ou abre a Restauração do Sistema.'
)
foreach ($s in $steps) { $t = New-Text $s 13 -Color '#C9D1D9'; $t.Margin = New-Thickness 0 0 0 8; $HomePage.List.Children.Add($t) | Out-Null }
$btnRecAll = New-Button 'Marcar todos os ajustes recomendados'
$btnApplyHome = New-Button 'Aplicar alterações' '#238636'
$HomePage.Bar.Children.Add($btnRecAll) | Out-Null
$HomePage.Bar.Children.Add($btnApplyHome) | Out-Null

# ---------------------------------------------------------------------------
# Aba: Limpeza
# ---------------------------------------------------------------------------
$CleanPage = New-Page 'Limpeza' 'Ligue o que deseja limpar, clique em "Analisar" para ver o espaço ocupado e depois em "Limpar selecionados". Arquivos em uso são pulados automaticamente.'
$script:CleanRows = @{}
foreach ($c in $CleanItems) {
    $row = New-SwitchRow $c.Name $c.Desc $c.Rec $(if ($c.Rec) { 'Recomendado' } else { $null })
    $row.Status.Foreground = New-Brush '#79B8FF'
    $script:CleanRows[$c.Id] = $row
    $CleanPage.List.Children.Add($row.Row) | Out-Null
}
$btnAnalyze = New-Button 'Analisar espaço' '#3A4250'
$btnClean   = New-Button 'Limpar selecionados' '#238636'
$CleanPage.Bar.Children.Add($btnAnalyze) | Out-Null
$CleanPage.Bar.Children.Add($btnClean) | Out-Null

function Invoke-Analyze {
    Set-Busy $true
    Write-Log 'Analisando espaço...'
    [long]$sum = 0
    foreach ($c in $CleanItems) {
        $row = $script:CleanRows[$c.Id]
        $row.Status.Text = 'calculando...'; Update-UI
        $size = Get-CleanSize $c
        $row.Status.Text = $(if ($size -ge 0) { Format-Size $size } else { 'tamanho calculado pelo Windows' })
        if ($size -gt 0 -and $row.Switch.IsChecked) { $sum += $size }
    }
    Write-Log "Total selecionado: $(Format-Size $sum)"
}

function Invoke-Clean {
    $sel = @($CleanItems | Where-Object { $script:CleanRows[$_.Id].Switch.IsChecked })
    if (-not $sel) { Show-Info 'Nenhum item de limpeza selecionado.'; return }
    $names = ($sel | ForEach-Object { "• $($_.Name)" }) -join "`n"
    if (-not (Ask "Os itens abaixo serão apagados definitivamente:`n`n$names`n`nDeseja continuar?" 'Warning')) { return }
    Set-Busy $true
    [long]$freed = 0
    foreach ($c in $sel) {
        $row = $script:CleanRows[$c.Id]
        Write-Log "Limpando: $($c.Name)"
        $row.Status.Text = 'limpando...'; Update-UI
        switch ($c.Special) {
            'recycle' {
                $before = Get-RecycleBinSize
                try { Clear-RecycleBin -Force -ErrorAction Stop } catch {}
                $after = Get-RecycleBinSize
            }
            'dism' {
                Write-Log '  Executando DISM /StartComponentCleanup (aguarde, pode demorar)...'
                $p = Start-Process -FilePath 'dism.exe' -ArgumentList '/Online', '/Cleanup-Image', '/StartComponentCleanup' -WindowStyle Hidden -PassThru
                $code = Wait-ProcessUI $p
                Write-Log "  DISM terminou (código $code)."
                $before = 0; $after = 0
            }
            default {
                $paths = & $c.Paths
                $before = Get-PathsSize $paths
                if ($c.Pre) { & $c.Pre }
                Clear-Paths $paths
                if ($c.Post) { & $c.Post }
                $after = Get-PathsSize $paths
            }
        }
        $got = [Math]::Max(0, $before - $after)
        $freed += $got
        $row.Status.Text = $(if ($c.Special -eq 'dism') { 'concluído' } else { "liberado: $(Format-Size $got)" })
        Write-Log "  ✓ $(Format-Size $got) liberados"
    }
    Write-Log "Limpeza concluída. Total liberado: $(Format-Size $freed)"
    Show-Info "Limpeza concluída!`n`nEspaço liberado: $(Format-Size $freed)"
}
$btnAnalyze.Add_Click({ Invoke-Safe { Invoke-Analyze } })
$btnClean.Add_Click({ Invoke-Safe { Invoke-Clean } })

# ---------------------------------------------------------------------------
# Aba: Aplicativos
# ---------------------------------------------------------------------------
$AppsPage = New-Page 'Aplicativos' 'Ligue a chave dos apps que você quer DESINSTALAR. Nada é removido sem a sua confirmação. WebView2, Microsoft Store, componentes do sistema e o login de jogos Xbox (Game Pass) são protegidos e nunca aparecem aqui.'
$showAllRow = New-SwitchRow 'Mostrar também os outros apps da Store instalados' 'Lista todos os apps removíveis, não só os de fábrica conhecidos.' $false
$showAllRow.Row.Margin = New-Thickness 0 0 0 0
$showAllRow.Row.Width = 560
$AppsPage.Top.Children.Add($showAllRow.Row) | Out-Null

$refusedBox = New-Object System.Windows.Controls.Border
$refusedBox.Background = New-Brush '#2D1B1B'; $refusedBox.CornerRadius = New-Object System.Windows.CornerRadius(6)
$refusedBox.Padding = New-Thickness 12 8 12 8; $refusedBox.Margin = New-Thickness 0 8 0 0
$refusedBox.Visibility = 'Collapsed'
$refusedPanel = New-Object System.Windows.Controls.StackPanel
$refusedPanel.Children.Add((New-Text 'Não foi removido (o Windows recusou)' 13 -Bold -Color '#F85149')) | Out-Null
$refusedText = New-Text '' 12 -Color '#E6A1A1'
$refusedPanel.Children.Add($refusedText) | Out-Null
$refusedBox.Child = $refusedPanel
$AppsPage.Footer.Children.Add($refusedBox) | Out-Null

$btnAppsSuggest = New-Button 'Marcar sugeridos' '#3A4250'
$btnAppsNone    = New-Button 'Desmarcar todos' '#3A4250'
$btnAppsReload  = New-Button 'Recarregar lista' '#3A4250'
$btnAppsRemove  = New-Button 'Desinstalar selecionados' '#DA3633'
foreach ($b in $btnAppsSuggest, $btnAppsNone, $btnAppsReload, $btnAppsRemove) { $AppsPage.Bar.Children.Add($b) | Out-Null }

$script:AppRows = @()

function Load-Apps {
    Set-Busy $true
    $AppsPage.List.Children.Clear()
    $script:AppRows = @()
    Write-Log 'Lendo aplicativos instalados...'
    $all = @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Where-Object { -not $_.IsFramework } | Sort-Object -Property Name -Unique)
    $seen = @{}
    foreach ($d in $BloatDefs) {
        foreach ($p in $all) {
            if ($seen.ContainsKey($p.Name)) { continue }
            if ($p.Name -notlike $d[0]) { continue }
            if (Test-ProtectedApp $p.Name) { continue }
            $seen[$p.Name] = $true
            $row = New-SwitchRow $d[1] $p.Name $false $(if ($d[2]) { 'Sugerido' } else { $null })
            $script:AppRows += [pscustomobject]@{ Package = $p.Name; Friendly = $d[1]; Suggested = [bool]$d[2]; Row = $row }
            $AppsPage.List.Children.Add($row.Row) | Out-Null
        }
    }
    if ($showAllRow.Switch.IsChecked) {
        foreach ($p in $all) {
            if ($seen.ContainsKey($p.Name)) { continue }
            if (Test-ProtectedApp $p.Name) { continue }
            if ($p.NonRemovable -or $p.SignatureKind -eq 'System') { continue }
            $seen[$p.Name] = $true
            $row = New-SwitchRow $p.Name 'Outro app instalado' $false
            $script:AppRows += [pscustomobject]@{ Package = $p.Name; Friendly = $p.Name; Suggested = $false; Row = $row }
            $AppsPage.List.Children.Add($row.Row) | Out-Null
        }
    }
    if (-not $script:AppRows) {
        $AppsPage.List.Children.Add((New-Text 'Nenhum app desnecessário encontrado. 🎉' 14 -Color '#3FB950')) | Out-Null
    }
    Write-Log "$($script:AppRows.Count) app(s) listados."
}

function Remove-SelectedApps {
    $sel = @($script:AppRows | Where-Object { $_.Row.Switch.IsChecked })
    if (-not $sel) { Show-Info 'Nenhum app selecionado. Ligue a chave dos apps que deseja remover.'; return }
    $names = ($sel | ForEach-Object { "• $($_.Friendly)" }) -join "`n"
    if (-not (Ask "Os seguintes aplicativos serão DESINSTALADOS:`n`n$names`n`nDeseja continuar?" 'Warning')) { return }
    Set-Busy $true
    if (-not (New-RestorePoint)) { return }
    Write-Log 'Lendo pacotes provisionados (para não voltarem em novos usuários)...'
    $prov = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue)
    $refused = New-Object System.Collections.ArrayList
    foreach ($a in $sel) {
        Write-Log "Removendo: $($a.Friendly) ($($a.Package))"
        $a.Row.Status.Text = 'removendo...'; Update-UI
        $err = $null
        foreach ($pkg in @(Get-AppxPackage -AllUsers -Name $a.Package -ErrorAction SilentlyContinue)) {
            try { Remove-AppxPackage -Package $pkg.PackageFullName -AllUsers -ErrorAction Stop }
            catch {
                try { Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction Stop }
                catch { $err = $_.Exception.Message }
            }
            Update-UI
        }
        foreach ($pp in $prov | Where-Object { $_.DisplayName -eq $a.Package }) {
            try { Remove-AppxProvisionedPackage -Online -PackageName $pp.PackageName -ErrorAction Stop | Out-Null } catch {}
        }
        $still = Get-AppxPackage -AllUsers -Name $a.Package -ErrorAction SilentlyContinue
        if ($still) {
            [void]$refused.Add($a.Friendly)
            $a.Row.Status.Foreground = New-Brush '#F85149'
            $a.Row.Status.Text = 'o Windows recusou'
            Write-Log "  ! não foi removido (o Windows recusou)$(if ($err) { ": $err" })"
        } else {
            $a.Row.Status.Text = 'removido'
            Write-Log '  ✓ removido'
        }
    }
    if ($refused.Count) {
        $refusedText.Text = ($refused -join ', ')
        $refusedBox.Visibility = 'Visible'
    }
    $ok = $sel.Count - $refused.Count
    $msg = "$ok app(s) removido(s)."
    if ($refused.Count) { $msg += "`n`nNão foi removido (o Windows recusou):`n" + (($refused | ForEach-Object { "• $_" }) -join "`n") }
    Show-Info $msg
    Load-Apps
}

$btnAppsSuggest.Add_Click({ foreach ($a in $script:AppRows) { $a.Row.Switch.IsChecked = $a.Suggested } })
$btnAppsNone.Add_Click({ foreach ($a in $script:AppRows) { $a.Row.Switch.IsChecked = $false } })
$btnAppsReload.Add_Click({ Invoke-Safe { Load-Apps } })
$btnAppsRemove.Add_Click({ Invoke-Safe { Remove-SelectedApps } })
$showAllRow.Switch.Add_Click({ Invoke-Safe { Load-Apps } })

# ---------------------------------------------------------------------------
# Abas de ajustes
# ---------------------------------------------------------------------------
$script:TweakRows = @{}
$CategoryIntro = @{
    'Jogos e desempenho'     = 'Ajustes para mais FPS e menos travadas. Alguns só valem depois de reiniciar o PC.'
    'Privacidade e anúncios' = 'Menos propaganda, menos coleta de dados e menos coisas rodando em segundo plano.'
    'Serviços'               = 'Desliga serviços que ficam rodando sem necessidade. Todos podem ser religados nesta mesma tela.'
    'Windows Update'         = 'Controla como o Windows se atualiza. Lembre de atualizar manualmente de vez em quando para receber correções de segurança.'
}

function Update-TweakStatus {
    foreach ($t in $Tweaks) {
        $r = $script:TweakRows[$t.Id]
        if (Test-Applied $t.Id) { $r.Status.Text = '● aplicado'; $r.Status.Foreground = New-Brush '#3FB950' }
        else { $r.Status.Text = '' }
    }
}

foreach ($cat in 'Jogos e desempenho', 'Privacidade e anúncios', 'Serviços', 'Windows Update') {
    $page = New-Page $cat ($CategoryIntro[$cat] + ' Chave ligada = ajuste ativo.')
    foreach ($t in $Tweaks | Where-Object { $_.Category -eq $cat }) {
        $note = $null
        if ($t.Detect) { try { $note = & $t.Detect } catch {} }
        $row = New-SwitchRow $t.Name $t.Desc (Test-Applied $t.Id) $(if ($t.Recommended) { 'Recomendado' } else { $null }) $note
        $script:TweakRows[$t.Id] = $row
        $page.List.Children.Add($row.Row) | Out-Null
    }
    $bRec = New-Button 'Marcar recomendados desta aba' '#3A4250'
    $bRec.Tag = $cat
    $bRec.Add_Click({
        $c = $this.Tag
        foreach ($t in $Tweaks | Where-Object { $_.Category -eq $c -and $_.Recommended }) { $script:TweakRows[$t.Id].Switch.IsChecked = $true }
    })
    $bApply = New-Button 'Aplicar alterações' '#238636'
    $bApply.Add_Click({ Invoke-Safe { Invoke-TweakChanges } })
    $page.Bar.Children.Add($bRec) | Out-Null
    $page.Bar.Children.Add($bApply) | Out-Null
}
Update-TweakStatus

function Invoke-TweakChanges {
    $toApply  = @($Tweaks | Where-Object { $script:TweakRows[$_.Id].Switch.IsChecked -and -not (Test-Applied $_.Id) })
    $toRevert = @($Tweaks | Where-Object { -not $script:TweakRows[$_.Id].Switch.IsChecked -and (Test-Applied $_.Id) })
    if (-not $toApply -and -not $toRevert) { Show-Info 'Nenhuma mudança: as chaves já estão iguais ao estado atual do PC.'; return }

    $msg = ''
    if ($toApply)  { $msg += "Serão APLICADOS:`n" + (($toApply | ForEach-Object { "• $($_.Name)" }) -join "`n") + "`n`n" }
    if ($toRevert) { $msg += "Serão DESFEITOS (volta ao original):`n" + (($toRevert | ForEach-Object { "• $($_.Name)" }) -join "`n") + "`n`n" }
    if (-not (Ask ($msg + 'Deseja continuar?'))) { return }

    Set-Busy $true
    if ($toApply -and -not (New-RestorePoint)) { return }

    foreach ($t in $toApply) {
        Write-Log "▶ Aplicando: $($t.Name)"
        $script:CurrentTweak = $t.Id
        [void](Get-UndoList)
        try { & $t.Apply; Write-Log '  ✓ concluído' }
        catch { Write-Log "  ! erro: $($_.Exception.Message) (o que já foi alterado pode ser desfeito)" }
        if (-not $script:Applied.Contains($t.Id)) { [void]$script:Applied.Add($t.Id) }
        Save-State
    }
    foreach ($t in $toRevert) {
        Write-Log "↺ Desfazendo: $($t.Name)"
        Undo-Tweak $t.Id
        Write-Log '  ✓ restaurado'
    }
    $script:CurrentTweak = $null
    Update-TweakStatus
    Set-Busy $false
    Write-Log 'Alterações concluídas.'
    if (Ask "Pronto! Algumas alterações (agendamento de GPU, serviços, mouse, efeitos visuais) só valem depois de reiniciar.`n`nDeseja reiniciar o PC agora?") {
        Write-Log 'Reiniciando em 5 segundos...'
        shutdown.exe /r /t 5 /c "$AppName : reiniciando para concluir as otimizações"
    }
}

$btnRecAll.Add_Click({ foreach ($t in $Tweaks | Where-Object { $_.Recommended }) { $script:TweakRows[$t.Id].Switch.IsChecked = $true }; Write-Log 'Ajustes recomendados marcados. Revise as abas e clique em "Aplicar alterações".' })
$btnApplyHome.Add_Click({ Invoke-Safe { Invoke-TweakChanges } })

# ---------------------------------------------------------------------------
# Aba: Inicialização
# ---------------------------------------------------------------------------
$StartPage = New-Page 'Inicialização' 'Programas que abrem junto com o Windows. Chave ligada = abre ao ligar o PC. Desligar não desinstala nada (é o mesmo que "Desabilitar" no Gerenciador de Tarefas).'
$btnStartReload = New-Button 'Recarregar' '#3A4250'
$btnStartApply  = New-Button 'Aplicar' '#238636'
$StartPage.Bar.Children.Add($btnStartReload) | Out-Null
$StartPage.Bar.Children.Add($btnStartApply) | Out-Null
$script:StartRows = @()

function Load-Startup {
    $StartPage.List.Children.Clear()
    $script:StartRows = @()
    foreach ($e in Get-StartupEntries | Sort-Object Name) {
        $row = New-SwitchRow $e.Name "$($e.Source) — $($e.Command)" $e.Enabled
        $script:StartRows += [pscustomobject]@{ Entry = $e; Row = $row }
        $StartPage.List.Children.Add($row.Row) | Out-Null
    }
    if (-not $script:StartRows) { $StartPage.List.Children.Add((New-Text 'Nenhum programa na inicialização.' 14 -Color '#8B949E')) | Out-Null }
}

function Apply-Startup {
    $changed = 0
    foreach ($s in $script:StartRows) {
        $want = [bool]$s.Row.Switch.IsChecked
        if ($want -eq $s.Entry.Enabled) { continue }
        if (-not (Test-Path -LiteralPath $s.Entry.Approved)) { New-Item -Path $s.Entry.Approved -Force | Out-Null }
        New-ItemProperty -LiteralPath $s.Entry.Approved -Name $s.Entry.Name -Value (Get-StartupBytes $want) -PropertyType Binary -Force | Out-Null
        Write-Log "Inicialização: $($s.Entry.Name) → $(if ($want) { 'ligado' } else { 'desligado' })"
        $changed++
    }
    Show-Info "$changed programa(s) alterado(s). Vale a partir da próxima vez que o Windows iniciar."
    Load-Startup
}
$btnStartReload.Add_Click({ Invoke-Safe { Load-Startup } })
$btnStartApply.Add_Click({ Invoke-Safe { Apply-Startup } })

# ---------------------------------------------------------------------------
# Aba: Restaurar
# ---------------------------------------------------------------------------
$RestorePage = New-Page 'Restaurar' 'Tudo que este app altera fica registrado, com os valores originais, em C:\ProgramData\BaronisOptimization. Use as opções abaixo para voltar atrás.'
function Add-RestoreAction([string]$Title, [string]$Desc, [string]$ButtonText, [string]$Color) {
    $border = New-Object System.Windows.Controls.Border
    $border.Background = New-Brush '#232833'; $border.CornerRadius = New-Object System.Windows.CornerRadius(8)
    $border.Padding = New-Thickness 14 12 14 12; $border.Margin = New-Thickness 0 0 0 8
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Children.Add((New-Text $Title 14 -Bold)) | Out-Null
    $d = New-Text $Desc 12 -Color '#8B949E'; $d.Margin = New-Thickness 0 3 0 8
    $sp.Children.Add($d) | Out-Null
    $b = New-Button $ButtonText $Color; $b.HorizontalAlignment = 'Left'
    $sp.Children.Add($b) | Out-Null
    $border.Child = $sp
    $RestorePage.List.Children.Add($border) | Out-Null
    return $b
}
$btnUndoAll  = Add-RestoreAction 'Desfazer todas as alterações deste app' 'Volta todos os ajustes (registro, serviços, tarefas, plano de energia) aos valores que estavam antes. Apps desinstalados podem ser instalados de novo pela Microsoft Store.' 'Desfazer tudo' '#DA3633'
$btnNewRp    = Add-RestoreAction 'Criar ponto de restauração agora' 'Cria um ponto de restauração manual do Windows.' 'Criar ponto' '#3A4250'
$btnRstrui   = Add-RestoreAction 'Restauração do Sistema do Windows' 'Abre a ferramenta do Windows para voltar o PC inteiro a um ponto de restauração anterior.' 'Abrir Restauração do Sistema' '#3A4250'
$btnOpenLogs = Add-RestoreAction 'Logs e backups' 'Abre a pasta com os logs de tudo que foi feito e as cópias das tarefas apagadas.' 'Abrir pasta' '#3A4250'

$btnUndoAll.Add_Click({ Invoke-Safe {
    $ids = @($script:Applied)
    if (-not $ids) { Show-Info 'Não há alterações deste app para desfazer.'; return }
    if (-not (Ask "Desfazer TODAS as $($ids.Count) alterações feitas pelo $AppName?" 'Warning')) { return }
    Set-Busy $true
    foreach ($id in $ids) {
        $t = $Tweaks | Where-Object { $_.Id -eq $id }
        Write-Log "↺ Desfazendo: $(if ($t) { $t.Name } else { $id })"
        Undo-Tweak $id
        if ($script:TweakRows.ContainsKey($id)) { $script:TweakRows[$id].Switch.IsChecked = $false }
    }
    Update-TweakStatus
    Write-Log 'Todas as alterações foram desfeitas.'
    Show-Info 'Todas as alterações foram desfeitas. Reinicie o PC para concluir.'
} })
$btnNewRp.Add_Click({ Invoke-Safe { Set-Busy $true; if (New-RestorePoint -Force) { Show-Info 'Ponto de restauração criado.' } } })
$btnRstrui.Add_Click({ Start-Process 'rstrui.exe' })
$btnOpenLogs.Add_Click({ Start-Process 'explorer.exe' $DataDir })

# ---------------------------------------------------------------------------
# Inicialização da janela
# ---------------------------------------------------------------------------
$Window.Add_ContentRendered({
    Invoke-Safe {
        Write-Log "$AppName $AppVersion iniciado."
        try {
            $os  = Get-CimInstance Win32_OperatingSystem
            $cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
            $gpu = (Get-CimInstance Win32_VideoController | ForEach-Object { $_.Name }) -join ' + '
            $ram = [Math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
            $sys = Get-PSDrive -Name ($env:SystemDrive.TrimEnd(':')) -ErrorAction SilentlyContinue
            $free = if ($sys) { Format-Size $sys.Free } else { '?' }
            $SysInfo.Text = "$($os.Caption)  •  $cpu  •  $gpu  •  $ram GB RAM  •  Livre em ${env:SystemDrive}: $free"
        } catch { $SysInfo.Text = '' }
        Load-Startup
        Load-Apps
    }
})

Update-TweakStatus
try {
    [void]$Window.ShowDialog()
} catch {
    [System.Windows.MessageBox]::Show("Erro fatal: $($_.Exception.Message)", $AppName, 'OK', 'Error') | Out-Null
}
