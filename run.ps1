<#
  Open-Qwen3 - roda o Qwen3 em qualquer PC Windows, so com a CPU e a RAM.

  Uso:
    .\run.ps1                  # escolhe o melhor modelo para a sua RAM e abre o chat
    .\run.ps1 -Model 4B     # escolhe um modelo especifico
    .\run.ps1 server           # interface web + API em http://localhost:8080
    .\run.ps1 list             # lista os modelos e mostra quais cabem neste PC
    .\run.ps1 info             # mostra o que foi detectado na maquina

  Em uma linha:
    irm https://raw.githubusercontent.com/OpenWorld-lab/Open-Qwen3/main/run.ps1 | iex
#>
param(
    [ValidateSet('chat', 'server', 'info', 'list')]
    [string]$Mode = 'chat',
    [string]$Model = '',
    [int]$Ctx = 0,
    [int]$Threads = 0,
    [int]$Port = 8080
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$LlamaTag = 'b13081'

# Do maior para o menor. MinRamGB = RAM total recomendada.
$Models = @(
    @{ Id = '8B'; Label = 'Qwen3 8B'; Repo = 'Qwen/Qwen3-8B-GGUF'; File = 'Qwen3-8B-Q4_K_M.gguf'; SizeGB = 5.03; MinRamGB = 12 },
    @{ Id = '4B'; Label = 'Qwen3 4B'; Repo = 'Qwen/Qwen3-4B-GGUF'; File = 'Qwen3-4B-Q4_K_M.gguf'; SizeGB = 2.5; MinRamGB = 8 },
    @{ Id = '1.7B'; Label = 'Qwen3 1.7B'; Repo = 'Qwen/Qwen3-1.7B-GGUF'; File = 'Qwen3-1.7B-Q8_0.gguf'; SizeGB = 1.83; MinRamGB = 7 },
    @{ Id = '0.6B'; Label = 'Qwen3 0.6B'; Repo = 'Qwen/Qwen3-0.6B-GGUF'; File = 'Qwen3-0.6B-Q8_0.gguf'; SizeGB = 0.64; MinRamGB = 5 }
)

if ($PSScriptRoot) { $Root = $PSScriptRoot } else { $Root = Join-Path $HOME 'open-qwen3' }
$BinDir = Join-Path $Root 'bin'
$ModelDir = Join-Path $Root 'models'
New-Item -ItemType Directory -Force $BinDir, $ModelDir | Out-Null

function Say($msg) { Write-Host "[open-qwen3] $msg" -ForegroundColor Cyan }
function Warn($msg) { Write-Host "[open-qwen3] $msg" -ForegroundColor Yellow }

function Get-Download($url, $dest) {
    $tmp = "$dest.part"
    & curl.exe -L --fail --retry 5 --retry-delay 3 -C - -o $tmp $url
    if ($LASTEXITCODE -ne 0) { throw "Falha ao baixar $url" }
    Move-Item -Force $tmp $dest
}

$cs = Get-CimInstance Win32_ComputerSystem
$RamGB = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
$Cores = (Get-CimInstance Win32_Processor | Measure-Object NumberOfCores -Sum).Sum
$CpuName = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
$Arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }
$FreeDiskGB = [math]::Round((Get-PSDrive ((Get-Item $Root).PSDrive.Name)).Free / 1GB, 1)

if ($Mode -eq 'list') {
    Say "RAM deste PC: $RamGB GB"
    foreach ($m in $Models) {
        $fit = if ($RamGB -ge $m.MinRamGB) { 'cabe' } else { "precisa de $($m.MinRamGB) GB" }
        Write-Host ("  {0,-10} {1,-22} {2,5} GB   {3}" -f $m.Id, $m.Label, $m.SizeGB, $fit)
    }
    return
}

if ($Model) {
    $Pick = $Models | Where-Object { $_.Id -eq $Model } | Select-Object -First 1
    if (-not $Pick) { throw "Modelo desconhecido: $Model. Opcoes: $(($Models | ForEach-Object { $_.Id }) -join ', ')" }
} else {
    $Pick = $Models | Where-Object { $RamGB -ge $_.MinRamGB } | Select-Object -First 1
    if (-not $Pick) { $Pick = $Models[-1] }
}
if ($Threads -le 0) { $Threads = [math]::Max(1, $Cores) }
if ($Ctx -le 0) { if ($RamGB -ge 16) { $Ctx = 8192 } else { $Ctx = 4096 } }

Say "CPU: $CpuName ($Cores nucleos, $Arch)"
Say "RAM: $RamGB GB | Disco livre: $FreeDiskGB GB"
Say "Modelo: $($Pick.Label) (~$($Pick.SizeGB) GB) | contexto $Ctx | $Threads threads"
if ($RamGB -lt $Pick.MinRamGB) { Warn "Este modelo pede $($Pick.MinRamGB) GB de RAM. Vai rodar, mas pode ficar bem lento." }
if ($Mode -eq 'info') { return }

$Cli = Join-Path $BinDir 'llama-cli.exe'
$Server = Join-Path $BinDir 'llama-server.exe'
if (-not (Test-Path $Server)) {
    $zipName = "llama-$LlamaTag-bin-win-cpu-$Arch.zip"
    Say "Baixando llama.cpp ($zipName)..."
    $zip = Join-Path $Root $zipName
    Get-Download "https://github.com/ggml-org/llama.cpp/releases/download/$LlamaTag/$zipName" $zip
    $tmpDir = Join-Path $Root 'llama-tmp'
    Expand-Archive -Force $zip $tmpDir
    $src = (Get-ChildItem $tmpDir -Recurse -Filter 'llama-server.exe' | Select-Object -First 1).DirectoryName
    if (-not $src) { throw 'llama-server.exe nao encontrado no pacote' }
    Copy-Item -Recurse -Force (Join-Path $src '*') $BinDir
    Remove-Item -Recurse -Force $tmpDir, $zip
}

$ModelPath = Join-Path $ModelDir $Pick.File
if (-not (Test-Path $ModelPath)) {
    if ($FreeDiskGB -lt ($Pick.SizeGB + 1)) { throw "Disco cheio: precisa de ~$($Pick.SizeGB + 1) GB livres, tem $FreeDiskGB GB." }
    Say "Baixando o modelo ($($Pick.SizeGB) GB). Se a internet cair, rode de novo que ele continua de onde parou."
    Get-Download "https://huggingface.co/$($Pick.Repo)/resolve/main/$($Pick.File)" $ModelPath
}

$common = @('-m', $ModelPath, '-c', $Ctx, '-t', $Threads, '-ngl', '0', '--jinja')
if ($Mode -eq 'server') {
    Say "Abra http://localhost:$Port no navegador (Ctrl+C para parar)."
    & $Server @common --host 127.0.0.1 --port $Port
} else {
    Say "Chat no terminal. Digite /exit para sair."
    & $Cli @common
}
