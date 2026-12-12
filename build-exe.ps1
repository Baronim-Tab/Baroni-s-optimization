# Gera "BaronisOptimization.exe" a partir do script, usando o módulo gratuito ps2exe.
# Execute no Windows:  clique com o botão direito > "Executar com o PowerShell"
$ErrorActionPreference = 'Stop'
if (-not (Get-Module -ListAvailable -Name ps2exe)) {
    Write-Host 'Instalando o módulo ps2exe (uma única vez)...'
    Install-Module -Name ps2exe -Scope CurrentUser -Force
}
Import-Module ps2exe
Invoke-ps2exe -inputFile "$PSScriptRoot\BaronisOptimization.ps1" -outputFile "$PSScriptRoot\BaronisOptimization.exe" `
    -noConsole -requireAdmin -STA -title "Baroni's optimization" -product "Baroni's optimization" -version '1.0.0'
Write-Host "Pronto: $PSScriptRoot\BaronisOptimization.exe"
Read-Host 'Pressione Enter para fechar'
