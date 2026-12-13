# 01_carregar_rotura.ps1 — base Guadiana: carrega o cenário B1 (rotura-alqueva) no esquema "rotura"
#
# Correr a partir da pasta do projeto SQL, numa janela PowerShell normal (não precisa de administrador):
#   cd "$HOME\Documents\ArcGIS\Projects\SQL"
#   powershell -ExecutionPolicy Bypass -File .\carga\01_carregar_rotura.ps1
#
# Passos: 1) cria as tabelas (sql\01) 2) exporta as camadas da gdb para SQL com ogr2ogr (driver PGDump)
#         3) carrega esses SQL e os CSV no esquema "staging" 4) passa tudo para "rotura" (sql\02)
#         5) corre as verificações (sql\03) e grava o resultado em carga\log\
# A password é pedida no início e só existe enquanto o script corre (não fica gravada em lado nenhum).

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [Text.Encoding]::UTF8   # o psql escreve em UTF-8 (acentos no ecrã e no log)

# ---------------------------------------------------------------- caminhos
$PG      = "C:\Program Files\PostgreSQL\17"
$PSQL    = "$PG\bin\psql.exe"
$OGR     = "$PG\bin\ogr2ogr.exe"
$RAIZ    = Split-Path $PSScriptRoot -Parent                     # ...\Projects\SQL
$ORIGEM  = "$HOME\Documents\ArcGIS\Projects\rotura-alqueva"
$GDB     = "$ORIGEM\resultados\p13\mapas\b1.gdb"
$CSV_FS  = "$ORIGEM\dados\vetor\bgri2021\fs2021_corredor.csv"
$CSV_PEX = "$ORIGEM\data\referencia_peext.csv"
$DUMP    = "$PSScriptRoot\dump"
$LOG     = "$PSScriptRoot\log"
New-Item -ItemType Directory -Force -Path $DUMP, $LOG | Out-Null

foreach ($f in $PSQL, $OGR, $GDB, $CSV_FS, $CSV_PEX) {
    if (-not (Test-Path $f)) { throw "Não encontrei: $f" }
}

# GDAL/PROJ do PostGIS (só para este processo)
$env:GDAL_DATA = "$PG\gdal-data"
$env:PROJ_LIB  = "$PG\share\contrib\postgis-3.5\proj"
$env:PROJ_DATA = $env:PROJ_LIB

# ---------------------------------------------------------------- ligação
$env:PGHOST = "localhost"; $env:PGPORT = "5432"; $env:PGDATABASE = "guadiana"; $env:PGUSER = "gustavo"
$env:PGCLIENTENCODING = "UTF8"
$env:PGOPTIONS = "-c client_min_messages=warning"   # esconde os NOTICE do PostgreSQL
$seg = Read-Host "Password do utilizador gustavo" -AsSecureString
$env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
    [Runtime.InteropServices.Marshal]::SecureStringToBSTR($seg))

function Psql([string[]]$a) {
    & $PSQL -X -q -v ON_ERROR_STOP=1 @a
    if ($LASTEXITCODE -ne 0) { throw "psql falhou ($($a -join ' '))" }
}

try {
    $t0 = Get-Date
    Psql @("-c", "SELECT current_user, version();")

    # ------------------------------------------------------------ 1. tabelas
    Write-Host "`n[1/5] A criar as tabelas (sql\01_esquema_rotura.sql)..." -ForegroundColor Cyan
    Psql @("-f", "$RAIZ\sql\01_esquema_rotura.sql")

    # ------------------------------------------------------------ 2. gdb -> SQL (PGDump)
    Write-Host "`n[2/5] A exportar as camadas da b1.gdb para SQL (ogr2ogr / PGDump)..." -ForegroundColor Cyan
    $camadas = "limite_modelo", "celulas_malha", "inundacao_max", "agua_antes_rotura", "area_inundada_rotura",
               "isocronas", "bgri2021", "jrc_pop2021", "catastro_huelva", "localidades"
    foreach ($c in $camadas) {
        $saida = "$DUMP\$c.sql"
        $tipo  = if ($c -eq "localidades") { "POINT" } else { "PROMOTE_TO_MULTI" }
        & $OGR -f PGDump $saida $GDB $c -nlt $tipo `
            -lco SCHEMA=staging -lco CREATE_SCHEMA=OFF -lco DROP_TABLE=IF_EXISTS `
            -lco GEOMETRY_NAME=geom -lco FID=ogc_fid -lco SRID=25829 -lco SPATIAL_INDEX=NONE
        if ($LASTEXITCODE -ne 0) { throw "ogr2ogr falhou na camada $c" }
        "{0,-22} {1,8:N1} MB" -f $c, ((Get-Item $saida).Length / 1MB) | Write-Host
    }

    # ------------------------------------------------------------ 3. SQL + CSV -> staging
    Write-Host "`n[3/5] A carregar no esquema staging..." -ForegroundColor Cyan
    foreach ($c in $camadas) {
        Write-Host "  $c"
        Psql @("-f", "$DUMP\$c.sql")
    }
    $fs  = $CSV_FS  -replace '\\', '/'
    $pex = $CSV_PEX -replace '\\', '/'
    Psql @("-c", "\copy staging.fs2021 FROM '$fs' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')")
    Psql @("-c", "\copy staging.peext FROM '$pex' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')")

    # ------------------------------------------------------------ 4. staging -> rotura
    Write-Host "`n[4/5] A passar para o esquema rotura (sql\02_transferir_rotura.sql)..." -ForegroundColor Cyan
    Psql @("-f", "$RAIZ\sql\02_transferir_rotura.sql")

    # ------------------------------------------------------------ 5. verificações
    Write-Host "`n[5/5] Verificações (sql\03_verificacoes.sql)..." -ForegroundColor Cyan
    $ficheiro = "$LOG\verificacoes_{0:yyyyMMdd_HHmm}.txt" -f (Get-Date)
    & $PSQL -X -f "$RAIZ\sql\03_verificacoes.sql" | Tee-Object -FilePath $ficheiro
    Write-Host ("`nFeito em {0:N0} s. Resultado gravado em {1}" -f ((Get-Date) - $t0).TotalSeconds, $ficheiro) -ForegroundColor Green
}
finally {
    Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
}
