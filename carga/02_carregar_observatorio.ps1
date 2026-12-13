# 02_carregar_observatorio.ps1 — base Guadiana: carrega o observatório das albufeiras no esquema "observatorio"
#
# Correr a partir da pasta do projeto SQL, numa janela PowerShell normal:
#   cd "$HOME\Documents\ArcGIS\Projects\SQL"
#   powershell -ExecutionPolicy Bypass -File .\carga\02_carregar_observatorio.ps1
#
# Origem: a pasta do projeto monsaraz-agua-alqueva ($ORIGEM), com dados\<albufeira>\*.csv e *.geojson.
# Passos: 1) cria as tabelas (sql\04)  2) gera um ficheiro SQL com um \copy por ficheiro de origem
#         3) carrega tudo no esquema staging  4) passa para "observatorio" (sql\05)
#         5) corre as verificações (sql\06) e grava o resultado em carga\log\
# A password é pedida no início e só existe enquanto o script corre.

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [Text.Encoding]::UTF8

# ---------------------------------------------------------------- caminhos
$PG     = "C:\Program Files\PostgreSQL\17"
$PSQL   = "$PG\bin\psql.exe"
$RAIZ   = Split-Path $PSScriptRoot -Parent
$ORIGEM = "$HOME\monsaraz-observatorio"
$DADOS  = "$ORIGEM\dados"
$LOG    = "$PSScriptRoot\log"
New-Item -ItemType Directory -Force -Path $LOG | Out-Null
foreach ($f in $PSQL, "$ORIGEM\albufeiras.json", "$DADOS\resumo_envolventes.csv", "$DADOS\resumo_fase3_ndwi10.csv") {
    if (-not (Test-Path $f)) { throw "Não encontrei: $f" }
}

# ---------------------------------------------------------------- ligação
$env:PGHOST = "localhost"; $env:PGPORT = "5432"; $env:PGDATABASE = "guadiana"; $env:PGUSER = "gustavo"
$env:PGCLIENTENCODING = "UTF8"
$env:PGOPTIONS = "-c client_min_messages=warning"
$seg = Read-Host "Password do utilizador gustavo" -AsSecureString
$env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
    [Runtime.InteropServices.Marshal]::SecureStringToBSTR($seg))

function Psql([string[]]$a) {
    & $PSQL -X -q -v ON_ERROR_STOP=1 @a
    if ($LASTEXITCODE -ne 0) { throw "psql falhou ($($a -join ' '))" }
}
function Caminho([string]$p) { return ($p -replace '\\', '/') }   # o psql quer barras normais

# Um \copy de CSV para uma tabela de staging, seguido do UPDATE que marca a albufeira
function CopiaCsv([string]$tabela, [string]$colunas, [string]$ficheiro, [string]$alb) {
    $f = Caminho $ficheiro
    return @(
        "\copy staging.$tabela ($colunas) FROM '$f' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')",
        "UPDATE staging.$tabela SET albufeira = '$alb' WHERE albufeira IS NULL;"
    )
}
# Um ficheiro JSON inteiro, linha a linha (delimitador e aspas que nunca aparecem no texto)
function CopiaJson([string]$ficheiro, [string]$alb, [string]$tipo) {
    $f = Caminho $ficheiro
    $a = if ($alb) { "'$alb'" } else { "NULL" }
    return @(
        "\copy staging.obs_json (linha) FROM '$f' WITH (FORMAT csv, DELIMITER E'\x02', QUOTE E'\x01', ENCODING 'UTF8')",
        "UPDATE staging.obs_json SET albufeira = $a, tipo = '$tipo' WHERE tipo IS NULL;"
    )
}

try {
    $t0 = Get-Date
    Psql @("-c", "SELECT current_user, version();")

    # ------------------------------------------------------------ 1. tabelas
    Write-Host "`n[1/5] A criar as tabelas (sql\04_esquema_observatorio.sql)..." -ForegroundColor Cyan
    Psql @("-f", "$RAIZ\sql\04_esquema_observatorio.sql")

    # ------------------------------------------------------------ 2. ficheiro de carga
    Write-Host "`n[2/5] A preparar a carga..." -ForegroundColor Cyan
    $L = New-Object System.Collections.Generic.List[string]
    $L.AddRange([string[]](CopiaJson "$ORIGEM\albufeiras.json" "" "albufeiras"))
    $L.Add("\copy staging.obs_envolventes FROM '$(Caminho "$DADOS\resumo_envolventes.csv")' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')")
    $L.Add("\copy staging.obs_controlo10 FROM '$(Caminho "$DADOS\resumo_fase3_ndwi10.csv")' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')")
    $albufeiras = Get-ChildItem $DADOS -Directory | Where-Object { Test-Path "$($_.FullName)\snirh_diario.csv" }
    foreach ($d in $albufeiras) {
        $a = $d.Name; $p = $d.FullName
        $L.AddRange([string[]](CopiaCsv "obs_snirh" "data, cota_m, n_registos_cota, volume_dam3" "$p\snirh_diario.csv" $a))
        $L.AddRange([string[]](CopiaCsv "obs_area" "data, agua_ha, valido_ha, lacuna_ha, lacuna_pct, n_granulos, cota_m, dif_dias" "$p\area_cota.csv" $a))
        $L.AddRange([string[]](CopiaCsv "obs_area10" "data, agua_ha, valido_ha, lacuna_ha, lacuna_pct, n_granulos, cota_m, dif_dias, agua_mndwi20_ha, nucleo_agua_pct" "$p\area_cota_ndwi10.csv" $a))
        $L.AddRange([string[]](CopiaCsv "obs_validacao" "data, cota_coerente, verificada_por" "$p\cota_validada.csv" $a))
        $L.AddRange([string[]](CopiaCsv "obs_qualidade" "data, nucleo_ha, nucleo_valido_pct, nucleo_agua_pct, mndwi_nucleo" "$p\qualidade.csv" $a))
        if (Test-Path "$p\qualidade_s2.csv") {
            $L.AddRange([string[]](CopiaCsv "obs_qualidade_s2" "data, nucleo_ha, erosao_m, nucleo_valido_pct, nucleo_agua_pct, nucleo_ndwi_pct, mndwi_nucleo" "$p\qualidade_s2.csv" $a))
        }
        $L.AddRange([string[]](CopiaJson "$p\envolvente.geojson" $a "envolvente"))
        if (Test-Path "$p\nucleo.geojson") { $L.AddRange([string[]](CopiaJson "$p\nucleo.geojson" $a "nucleo")) }
        if (Test-Path "$p\resumo.json")    { $L.AddRange([string[]](CopiaJson "$p\resumo.json" $a "resumo")) }
        Write-Host "  $a"
    }
    $sqlCarga = "$LOG\carga_observatorio.sql"
    [IO.File]::WriteAllLines($sqlCarga, $L, (New-Object Text.UTF8Encoding $false))

    # ------------------------------------------------------------ 3. staging
    Write-Host "`n[3/5] A carregar no esquema staging ($($albufeiras.Count) albufeiras)..." -ForegroundColor Cyan
    Psql @("-f", $sqlCarga)

    # ------------------------------------------------------------ 4. staging -> observatorio
    Write-Host "`n[4/5] A passar para o esquema observatorio (sql\05)..." -ForegroundColor Cyan
    Psql @("-f", "$RAIZ\sql\05_transferir_observatorio.sql")

    # ------------------------------------------------------------ 5. verificações
    Write-Host "`n[5/5] Verificações (sql\06)..." -ForegroundColor Cyan
    $ficheiro = "$LOG\verificacoes_observatorio_{0:yyyyMMdd_HHmm}.txt" -f (Get-Date)
    & $PSQL -X -f "$RAIZ\sql\06_verificacoes_observatorio.sql" | Tee-Object -FilePath $ficheiro
    Write-Host ("`nFeito em {0:N0} s. Resultado gravado em {1}" -f ((Get-Date) - $t0).TotalSeconds, $ficheiro) -ForegroundColor Green
}
finally {
    Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
}
