@echo off
rem ===== PAINEL OLLAMA - arquivo unico (batch + PowerShell) - versao 11 =====
set "BASE=%~dp0"
set "SELF=%~f0"
set "ABA=%~1"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$s=[IO.File]::ReadAllText($env:SELF); $i=$s.LastIndexOf('#PS-START'); Invoke-Expression $s.Substring($i)"
exit /b
#PS-START
$Base = $env:BASE.TrimEnd('\')
$CfgFile = Join-Path $Base "config.json"
$WebUI = Join-Path $Base "webui-env\Scripts\open-webui.exe"
$Host.UI.RawUI.WindowTitle = "PAINEL OLLAMA"

# ---------- configuracao salva ----------
function Carregar-Cfg {
    if (Test-Path $CfgFile) {
        try { return Get-Content $CfgFile -Raw | ConvertFrom-Json } catch {}
    }
    # padrao igual ao valor permanente do usuario (OLLAMA_CONTEXT_LENGTH = 16384)
    return [pscustomobject]@{ Contexto = 16384; Modelo = "hf.co/nvidia/NVIDIA-Nemotron-3.5-Bolt-E4B-4GB:Q4_K_M" }
}
$cfg = Carregar-Cfg

# ---------- utilitarios ----------
function Responde($url) {
    # 127.0.0.1 em vez de localhost: o localhost tenta ::1 primeiro e demora ~2 s para recusar neste PC (medido)
    $u = $url -replace 'localhost', '127.0.0.1'
    try { Invoke-WebRequest $u -UseBasicParsing -TimeoutSec 2 | Out-Null; return $true } catch { return $false }
}
function Esperar($url, $segundos) {
    for ($i = 0; $i -lt $segundos; $i += 2) {
        if (Responde $url) { return $true }
        Start-Sleep -Seconds 2
    }
    return $false
}
function Pausa { Write-Host ""; Read-Host "Enter para voltar ao menu" | Out-Null }
# Modelo carregado agora (texto de uma linha), lido do "ollama ps"
function Modelo-Carregado {
    try {
        $l = ollama ps 2>$null | Select-Object -Skip 1 | Where-Object { $_.Trim() -ne "" }
        if (-not $l) { return "nenhum (descarrega sozinho apos 30 min sem uso)" }
        return (($l | ForEach-Object { ($_.Trim() -replace '\s{2,}', ' | ') }) -join "  //  ")
    } catch { return "nao consegui ler" }
}

# ---------- acoes ----------
function Parar-Tudo {
    # compara com o caminho completo do projeto (um "*webui-env*" solto atingiria ambientes de outros projetos)
    $venvW = (Join-Path $Base "webui-env") + "\"
    $venvS = (Join-Path $Base "streamlit-env") + "\"
    Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith($venvW, [System.StringComparison]::OrdinalIgnoreCase) } | Stop-Process -Force -ErrorAction SilentlyContinue
    Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith($venvS, [System.StringComparison]::OrdinalIgnoreCase) } | Stop-Process -Force -ErrorAction SilentlyContinue
    # processos do Ollama, inclusive os que rodam dentro da pasta de instalacao dele (ex.: o motor que segura a VRAM)
    Get-Process | Where-Object { $_.Name -like "*ollama*" -or $_.Path -like "*\Ollama\*" } | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
}

function Iniciar-Ollama {
    $env:OLLAMA_CONTEXT_LENGTH = $cfg.Contexto
    $env:OLLAMA_FLASH_ATTENTION = "1"
    $env:OLLAMA_KV_CACHE_TYPE = "q8_0"
    $env:OLLAMA_KEEP_ALIVE = "30m"
    $env:OLLAMA_NO_CLOUD = "1"   # desliga os recursos de nuvem do Ollama
    Get-Process | Where-Object { $_.Name -like "*ollama*" -or $_.Path -like "*\Ollama\*" } | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
    Write-Host "Subindo Ollama (contexto $($cfg.Contexto))..."
    Start-Process powershell -ArgumentList "-NoExit", "-Command", "`$host.UI.RawUI.WindowTitle='OLLAMA SERVER'; ollama serve"
    if (-not (Esperar "http://localhost:11434" 60)) { Write-Host "ERRO: Ollama nao respondeu." -ForegroundColor Red; return $false }
    Write-Host "Ollama OK." -ForegroundColor Green
    return $true
}

function Carregar-Modelo {
    Write-Host "Carregando $($cfg.Modelo) na GPU..."
    try {
        $corpo = @{ model = $cfg.Modelo; prompt = ""; keep_alive = "30m" } | ConvertTo-Json
        Invoke-RestMethod -Uri "http://localhost:11434/api/generate" -Method Post -Body $corpo -ContentType "application/json" -TimeoutSec 180 | Out-Null
        Write-Host "Modelo carregado." -ForegroundColor Green
    } catch { Write-Host "Nao consegui pre-carregar o modelo '$($cfg.Modelo)'." -ForegroundColor Yellow }
}

function Iniciar-WebUI {
    if (-not (Test-Path $WebUI)) { Write-Host "ERRO: nao achei $WebUI" -ForegroundColor Red; return }
    if (Responde "http://localhost:8080") { Write-Host "Open WebUI ja esta rodando." -ForegroundColor Green; return }
    $env:DATA_DIR = Join-Path $Base "webui-data"
    # Desliga as chamadas extras ao modelo (poupa GPU/VRAM)
    $env:ENABLE_PERSISTENT_CONFIG = "False"
    $env:ENABLE_FOLLOW_UP_GENERATION = "False"
    $env:ENABLE_TITLE_GENERATION = "False"
    $env:ENABLE_TAGS_GENERATION = "False"
    $env:ENABLE_AUTOCOMPLETE_GENERATION = "False"
    $env:ENABLE_SEARCH_QUERY_GENERATION = "False"
    $env:ENABLE_RETRIEVAL_QUERY_GENERATION = "False"
    $env:DEFAULT_MODELS = $cfg.Modelo
    # Seguranca: sem compartilhamento com a comunidade e sem conexao OpenAI (nuvem, exige chave)
    $env:ENABLE_COMMUNITY_SHARING = "False"
    $env:ENABLE_OPENAI_API = "False"
    Write-Host "Subindo Open WebUI (1 a 3 min)..."
    Start-Process powershell -ArgumentList "-NoExit", "-Command", "`$host.UI.RawUI.WindowTitle='OPEN WEBUI'; & '$WebUI' serve"
    if (Esperar "http://localhost:8080" 300) { Write-Host "Open WebUI OK." -ForegroundColor Green }
    else { Write-Host "Ainda nao respondeu. Veja a janela OPEN WEBUI." -ForegroundColor Yellow }
}

function Opcao-IniciarTudo {
    $reiniciar = $true
    if (Responde "http://localhost:11434") {
        Write-Host "O Ollama ja esta em execucao. Reiniciar interrompe respostas em andamento." -ForegroundColor Yellow
        $resp = "" + (Read-Host "Reiniciar o Ollama? Digite S e Enter para reiniciar (Enter ou outra resposta mantem o Ollama como esta)")
        $reiniciar = ($resp.Trim().ToUpper() -eq "S")
    }
    if ($reiniciar) {
        if (Iniciar-Ollama) {
            Carregar-Modelo
            Iniciar-WebUI
            # so abre o navegador se o chat realmente respondeu
            if (Responde "http://localhost:8080") { Start-Process "http://localhost:8080" }
            Write-Host ""; ollama ps
        }
    } else {
        # Ollama mantido como esta: liga so o que falta (Iniciar-WebUI ja trata o chat ligado); sem recarregar modelo
        Write-Host "Ollama mantido como esta."
        Iniciar-WebUI
        if (Responde "http://localhost:8080") { Start-Process "http://localhost:8080" }
        Write-Host ""; ollama ps
    }
    Pausa
}
function Opcao-Streamlit {
    $venv = Join-Path $Base "streamlit-env"
    $exe = Join-Path $venv "Scripts\streamlit.exe"
    $app = Join-Path $Base "app.py"
    if (-not (Test-Path $exe)) {
        $r = Read-Host "Streamlit ainda nao instalado. Instalar agora (Python 3.11, alguns minutos)? (S/N)"
        if ($r -notmatch '^[sS]') { return }
        py -3.11 -m venv $venv
        & (Join-Path $venv "Scripts\pip.exe") install streamlit ollama
        if (-not (Test-Path $exe)) { Write-Host "Falha na instalacao." -ForegroundColor Red; Pausa; return }
        Write-Host "Streamlit instalado." -ForegroundColor Green
    }
    if (-not (Test-Path $app)) {
        Write-Host "Nao achei $app" -ForegroundColor Yellow
        Write-Host "Crie o arquivo app.py na pasta C:\_Ollama (o seu programa do projeto) e use esta opcao de novo."
        Pausa; return
    }
    # Ja esta rodando: so abre a pagina (uma vez)
    if (Responde "http://localhost:8501") { Start-Process "http://localhost:8501"; return }
    # --server.headless true: o Streamlit NAO abre o navegador sozinho (este menu abre uma unica pagina)
    # --browser.gatherUsageStats false: nao envia estatisticas de uso (projeto 100% local)
    # --server.address 127.0.0.1: o painel nao tem login; o parametro evita a escuta na rede e a consulta ao IP publico que o Streamlit faz no modo headless
    $args2 = "--server.headless true --browser.gatherUsageStats false --server.address 127.0.0.1"
    Start-Process powershell -ArgumentList "-NoExit", "-Command", "`$host.UI.RawUI.WindowTitle='STREAMLIT'; Set-Location '$Base'; & '$exe' run app.py $args2"
    if (Esperar "http://localhost:8501" 60) { Write-Host "Streamlit OK." -ForegroundColor Green; Start-Process "http://localhost:8501" }
    else { Write-Host "Nao respondeu. Veja a janela STREAMLIT." -ForegroundColor Yellow; Pausa }
}

# ---------- hardware (lido uma vez ao abrir; nao muda durante o uso) ----------
function Info-Hardware {
    $h = @{ CPU = "nao detectado"; Nucleos = "nao detectado"; GPU = "nao detectada"; VRAM = "nao detectada"; RAM = "nao detectada" }
    try {
        $c = Get-CimInstance Win32_Processor | Select-Object -First 1
        $h.CPU = ($c.Name -replace '\s+', ' ').Trim()
        $h.Nucleos = "$($c.NumberOfCores) nucleos / $($c.NumberOfLogicalProcessors) threads"
    } catch {}
    try {
        $h.RAM = ("{0:N1} GB" -f ((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB))
    } catch {}
    try {
        if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) {
            $l = (& nvidia-smi --query-gpu=name,memory.total --format=csv,noheader,nounits 2>$null | Select-Object -First 1)
            if ($l) {
                $p = $l -split ','
                $h.GPU = $p[0].Trim()
                $h.VRAM = ("{0} MiB ({1:N1} GB)" -f $p[1].Trim(), ([double]$p[1].Trim() / 1024))
            }
        }
    } catch {}
    return $h
}

# ---------- menu ----------
$semOllama = -not (Get-Command ollama -ErrorAction SilentlyContinue)
Write-Host "Carregando informacoes do computador..."
$hw = Info-Hardware
# ---------- tela do menu (status coletado so sob demanda) ----------
# Largura util da janela (menos 1 coluna, para a linha nunca quebrar)
function Largura {
    try { return [Math]::Max(40, $Host.UI.RawUI.WindowSize.Width - 1) } catch { return 79 }
}
# Escreve uma linha completando com espacos ate a largura da janela (sobrescreve o desenho anterior)
function Linha($texto, $cor) {
    if ($texto.Length -gt $larg) { $texto = $texto.Substring(0, $larg - 3) + "..." } else { $texto = $texto.PadRight($larg) }
    if ($cor) { Write-Host $texto -ForegroundColor $cor } else { Write-Host $texto }
}
function Linha-Estado($rotulo, $valor, $cor) {
    Write-Host -NoNewline $rotulo
    Write-Host $valor.PadRight([Math]::Max(0, $larg - $rotulo.Length)) -ForegroundColor $cor
}
# Texto digitado no prompt (so existe enquanto a pessoa digita; zera ao dar Enter)
$global:Buf = ""
$descricoes = @{ "S" = "INICIAR VIA STREAMLIT (recomendado)"; "U" = "Atualizar status"; "1" = "Iniciar tudo (Ollama + chat)"; "2" = "Parar tudo"; "0" = "Sair (servidores continuam rodando)" }
# Teste rapido de porta local (so diz se ha alguem escutando): conecta em 127.0.0.1 e ::1 ao mesmo tempo e
# espera no maximo ~300 ms. Devolve as portas abertas. Para saber se o servico ja atende, usar Responde (HTTP).
function Portas-Abertas($portas) {
    $tentativas = @()
    foreach ($porta in $portas) {
        foreach ($ip in @([Net.IPAddress]::Loopback, [Net.IPAddress]::IPv6Loopback)) {
            try {
                $cli = New-Object Net.Sockets.TcpClient($ip.AddressFamily)
                $tentativas += [pscustomobject]@{ Porta = $porta; Cliente = $cli; Pedido = $cli.BeginConnect($ip, $porta, $null, $null) }
            } catch { }
        }
    }
    $relogio = [Diagnostics.Stopwatch]::StartNew()
    while ($relogio.ElapsedMilliseconds -lt 300 -and @($tentativas | Where-Object { -not $_.Pedido.IsCompleted }).Count -gt 0) {
        $achadas = @($tentativas | Where-Object { $_.Pedido.IsCompleted -and $_.Cliente.Connected } | ForEach-Object { $_.Porta } | Select-Object -Unique)
        if ($achadas.Count -eq @($portas).Count) { break }
        Start-Sleep -Milliseconds 10
    }
    $abertas = @($tentativas | Where-Object { $_.Pedido.IsCompleted -and $_.Cliente.Connected } | ForEach-Object { $_.Porta } | Select-Object -Unique)
    foreach ($tent in $tentativas) { try { $tent.Cliente.Close() } catch { } }
    return $abertas
}
# Coleta o status UMA vez (sondagens de rede) e guarda a data/hora da coleta.
# Chamada so na abertura do menu, depois de uma opcao e quando a pessoa pede atualizacao - nunca durante a digitacao.
function Coletar-Status {
    $abertas = @(Portas-Abertas @(11434, 8080, 8501))
    $global:StO = if ($abertas -contains 11434) { "LIGADO" } else { "desligado" }
    $global:StW = if ($abertas -contains 8080) { "LIGADO" } else { "desligado" }
    $global:StS = if ($abertas -contains 8501) { "LIGADO" } else { "desligado" }
    $global:StCarregado = if ($global:StO -eq "LIGADO") { Modelo-Carregado } else { "" }
    $global:StHora = Get-Date -Format 'dd/MM/yyyy HH:mm:ss'
}
# Servicos ligados agora (mesmo teste de porta usado para o status do menu)
function Servicos-Ligados {
    $abertas = @(Portas-Abertas @(11434, 8080, 8501))
    $lista = @()
    if ($abertas -contains 11434) { $lista += "Ollama" }
    if ($abertas -contains 8080) { $lista += "Open WebUI (chat)" }
    if ($abertas -contains 8501) { $lista += "Streamlit (painel)" }
    return $lista
}
# Espera o usuario digitar e dar Enter (leitura bloqueante: sem tempo limite e sem sondagem).
# Eco simples: cada caractere e escrito so no ponto atual do cursor; Backspace apaga com "`b `b"; Esc apaga o campo todo.
# Devolve o texto digitado ("" se Enter com o campo vazio). Limite de 10 caracteres imprimiveis; Tab e outras teclas sao ignoradas.
# Se a entrada for redirecionada (ReadKey falha), usa o Read-Host.
function Esperar-Opcao {
    $global:Buf = ""
    try {
        while ($true) {
            $k = [Console]::ReadKey($true)
            if ($k.Key -eq [ConsoleKey]::Enter) {
                $digitado = $global:Buf
                $global:Buf = ""
                Write-Host ""
                return $digitado
            }
            if ($k.Key -eq [ConsoleKey]::Backspace) {
                if ($global:Buf.Length -gt 0) {
                    $global:Buf = $global:Buf.Substring(0, $global:Buf.Length - 1)
                    Write-Host -NoNewline "`b `b"
                }
                continue
            }
            if ($k.Key -eq [ConsoleKey]::Escape) {
                if ($global:Buf.Length -gt 0) {
                    Write-Host -NoNewline ("`b `b" * $global:Buf.Length)
                    $global:Buf = ""
                }
                continue
            }
            $c = $k.KeyChar
            if (-not [char]::IsControl($c) -and $global:Buf.Length -lt 10) {
                $global:Buf = $global:Buf + [string]$c
                Write-Host -NoNewline ([string]$c)
            }
        }
    } catch {
        return ("" + (Read-Host "Escolha")).Trim()
    }
}
$recoletar = $true     # true = coletar o status antes de desenhar (abertura, depois de S/1/2 e quando a pessoa pede atualizacao)
while ($true) {
    $larg = Largura
    if ($recoletar) { Write-Host "Coletando status..."; Coletar-Status; $recoletar = $false }
    $co = if ($global:StO -eq "LIGADO") { "Green" } else { "DarkGray" }
    $cw = if ($global:StW -eq "LIGADO") { "Green" } else { "DarkGray" }
    $cs = if ($global:StS -eq "LIGADO") { "Green" } else { "DarkGray" }

    # a tela e redesenhada uma vez por Enter (nunca durante a digitacao)
    Clear-Host

    Linha "==========================================" "Cyan"
    Linha "            PAINEL OLLAMA" "Cyan"
    Linha "==========================================" "Cyan"
    if ($semOllama) { Linha "  ATENCAO: comando 'ollama' nao encontrado no PATH." "Red" }
    Linha-Estado "  Ollama    : " $global:StO $co
    Linha-Estado "  Open WebUI: " $global:StW $cw
    Linha-Estado "  Streamlit : " $global:StS $cs
    Linha "  Modelo padrao: $($cfg.Modelo)"
    if ($global:StO -eq "LIGADO") { Linha "  Carregado    : $($global:StCarregado)" }
    Linha "  Contexto     : $($cfg.Contexto)"
    Linha "  Status coletado em: $($global:StHora)" "DarkGray"
    Linha "------------------------------------------"
    Linha "  Processador  : $($hw.CPU)"
    Linha "  Nucleos      : $($hw.Nucleos)"
    Linha "  Placa video  : $($hw.GPU)"
    Linha "  VRAM         : $($hw.VRAM)"
    Linha "  RAM total    : $($hw.RAM)"
    Linha "------------------------------------------"
    Linha "  >> S) INICIAR VIA STREAMLIT (recomendado) <<" "Yellow"
    Linha ""
    Linha "  U) Atualizar status"
    Linha "------------------------------------------"
    Linha "  1) Iniciar tudo (Ollama + chat)"
    Linha "  2) Parar tudo"
    Linha "  0) Sair (servidores continuam rodando)"
    Linha "------------------------------------------"
    Linha "Para atualizar o status, pressione Enter (campo vazio) ou digite U e Enter." "DarkGray"
    $textoPrompt = "Digite a opcao e pressione Enter: "
    Write-Host -NoNewline $textoPrompt

    $txt = ([string](Esperar-Opcao)).Trim()
    if ($txt -eq "") { $recoletar = $true; continue }
    $op = $txt.ToUpper()
    if ($descricoes.ContainsKey($op)) {
        Write-Host ""
        Write-Host ("Opcao escolhida: " + $op + " - " + $descricoes[$op]) -ForegroundColor Cyan
        switch ($op) {
            "S" { Write-Host ""; Opcao-Streamlit; $recoletar = $true }
            "U" { $recoletar = $true }
            "1" { Write-Host ""; Opcao-IniciarTudo; $recoletar = $true }
            "2" {
                # >>> OPCAO2-INICIO
                Write-Host ""
                $ligados = @(Servicos-Ligados)
                if ($ligados.Count -eq 0) {
                    Write-Host "Nada esta ligado." -ForegroundColor Yellow
                    Start-Sleep -Seconds 2
                } else {
                    Write-Host "Serao encerrados:"
                    foreach ($nome in $ligados) { Write-Host ("  - " + $nome) }
                    Write-Host "Respostas em andamento serao interrompidas." -ForegroundColor Yellow
                    $resp = "" + (Read-Host "Confirmar desligamento? Digite S e Enter para confirmar (Enter ou outra resposta cancela)")
                    if ($resp.Trim().ToUpper() -eq "S") {
                        Write-Host "Desligando..."; Parar-Tudo; Write-Host "Tudo desligado." -ForegroundColor Green; Pausa
                    } else {
                        Write-Host "Cancelado. Nada foi desligado." -ForegroundColor Yellow
                        Start-Sleep -Seconds 2
                    }
                }
                $recoletar = $true
                # <<< OPCAO2-FIM
            }
            "0" { Write-Host ""; exit }
        }
    } else {
        Write-Host ""
        Write-Host ("Opcao invalida: '" + $txt + "'. Use uma das opcoes do menu.") -ForegroundColor Yellow
        Start-Sleep -Seconds 2
    }
}