import json
import os
import socket
import subprocess
import threading
import time
from pathlib import Path

import ollama
import streamlit as st

# ----------------------------------------------------------------- caminhos
BASE = Path(__file__).resolve().parent
CFG = BASE / "config.json"
LOGS = BASE / "logs"
WEBUI_EXE = BASE / "webui-env" / "Scripts" / "open-webui.exe"
DETACHED = 0x00000008 | 0x00000200  # DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP
PADRAO = {"Contexto": 16384, "Modelo": "hf.co/nvidia/NVIDIA-Nemotron-3.5-Bolt-E4B-4GB:Q4_K_M"}

# Tempos de referencia da barra de progresso (indicativos; a barra nao estima tempo restante).
LIMITE_OLLAMA_S = 60    # mesmo limite de esperar_porta(11434, ...)
LIMITE_WEBUI_S = 300    # mesmo limite de esperar_porta(8080, ...)
# Tempo de referencia da carga do modelo: maior tempo "llama-server started in" do modelo padrao
# (Nemotron) em logs/ollama.log: 31 cargas, minimo 5,38 s, mediana 13,55 s, maximo 44,68 s.
TEMPO_REF_MODELO_S = 45

st.set_page_config(page_title="Painel Ollama", page_icon="🦙", layout="wide")
st.markdown("""<style>
.block-container{padding-top:3.6rem;padding-bottom:1rem}
h1{font-size:1.6rem !important;line-height:1.3 !important;padding:0 0 .4rem 0 !important}
h3{font-size:1.1rem !important;line-height:1.4 !important;padding:.6rem 0 .3rem 0 !important}
[data-testid="stMetricValue"]{font-size:1.1rem}
[data-testid="stMetricValue"] *{white-space:normal !important;overflow:visible !important;text-overflow:clip !important;word-break:break-all}
[data-testid="stMetricLabel"]{font-size:.8rem}
.stButton button,.stLinkButton a{font-size:.85rem;padding:.25rem .75rem;min-height:2.1rem}
[data-testid="stVerticalBlock"]{gap:.7rem}
</style>""", unsafe_allow_html=True)


# ------------------------------------------------------------- configuracao
def ler_cfg():
    cfg = dict(PADRAO)
    try:
        cfg.update(json.loads(CFG.read_text(encoding="utf-8-sig")))
    except Exception:
        pass
    return cfg


def salvar_cfg(cfg):
    CFG.write_text(json.dumps(cfg, indent=4), encoding="ascii")


# ---------------------------------------------------------------- utilitarios
def porta_ativa(porta):
    try:
        with socket.create_connection(("127.0.0.1", porta), timeout=0.5):
            return True
    except OSError:
        return False


def esperar_porta(porta, segundos, ao_esperar=None):
    inicio = time.time()
    fim = inicio + segundos
    while time.time() < fim:
        if porta_ativa(porta):
            return True
        if ao_esperar:
            ao_esperar(time.time() - inicio)
        time.sleep(1)
    return False


def listar_modelos():
    try:
        return [(m.model, (m.size or 0) / 1e9) for m in ollama.list().models]
    except Exception:
        return []


def matar(*imagens):
    for img in imagens:
        subprocess.run(["taskkill", "/F", "/IM", img], capture_output=True)


def abrir_log(nome):
    LOGS.mkdir(exist_ok=True)
    return open(LOGS / nome, "ab")


# --------------------------------------------------------------------- acoes
def parar_ollama():
    matar("ollama.exe", "ollama app.exe")
    time.sleep(2)


def parar_webui():
    matar("open-webui.exe")
    time.sleep(1)


def ligar_ollama(ctx, ao_esperar=None):
    parar_ollama()
    env = os.environ.copy()
    env.update({
        "OLLAMA_CONTEXT_LENGTH": str(ctx),
        "OLLAMA_FLASH_ATTENTION": "1",
        "OLLAMA_KV_CACHE_TYPE": "q8_0",
        "OLLAMA_KEEP_ALIVE": "30m",
        "OLLAMA_NO_CLOUD": "1",  # desliga os recursos de nuvem do Ollama
    })
    log = abrir_log("ollama.log")
    subprocess.Popen(["ollama", "serve"], env=env, cwd=BASE, stdout=log,
                     stderr=log, stdin=subprocess.DEVNULL, creationflags=DETACHED)
    return esperar_porta(11434, LIMITE_OLLAMA_S, ao_esperar)


def ligar_webui(ao_esperar=None):
    if porta_ativa(8080):
        return True
    if not WEBUI_EXE.exists():
        return False
    env = os.environ.copy()
    env.update({
        "DATA_DIR": str(BASE / "webui-data"),
        "DEFAULT_MODELS": ler_cfg()["Modelo"],
        # Seguranca: sem compartilhamento com a comunidade e sem conexao OpenAI (nuvem, exige chave)
        "ENABLE_COMMUNITY_SHARING": "False",
        "ENABLE_OPENAI_API": "False",
        "ENABLE_PERSISTENT_CONFIG": "False",
        "ENABLE_FOLLOW_UP_GENERATION": "False",
        "ENABLE_TITLE_GENERATION": "False",
        "ENABLE_TAGS_GENERATION": "False",
        "ENABLE_AUTOCOMPLETE_GENERATION": "False",
        "ENABLE_SEARCH_QUERY_GENERATION": "False",
        "ENABLE_RETRIEVAL_QUERY_GENERATION": "False",
    })
    log = abrir_log("webui.log")
    subprocess.Popen([str(WEBUI_EXE), "serve"], env=env, cwd=BASE, stdout=log,
                     stderr=log, stdin=subprocess.DEVNULL, creationflags=DETACHED)
    return esperar_porta(8080, LIMITE_WEBUI_S, ao_esperar)


def carregar_modelo(modelo):
    try:
        ollama.generate(model=modelo, prompt="", keep_alive="30m")
        return True
    except Exception:
        return False


def carregar_modelo_com_tick(modelo, ao_esperar):
    """Executa carregar_modelo (bloqueante) em uma thread e chama ao_esperar a cada ~1 s."""
    resultado = {}

    def alvo():
        resultado["ok"] = carregar_modelo(modelo)

    thread = threading.Thread(target=alvo, daemon=True)
    inicio = time.time()
    thread.start()
    while thread.is_alive():
        ao_esperar(time.time() - inicio)
        thread.join(1)
    return resultado.get("ok", False)


def ler_linha_erro_modelo():
    """Ultima linha de erro de carga em logs/ollama.log (somente leitura); None se nao houver."""
    try:
        arq = LOGS / "ollama.log"
        with open(arq, "rb") as f:
            f.seek(0, os.SEEK_END)
            f.seek(max(0, f.tell() - 200_000))
            trecho = f.read().decode("utf-8", errors="ignore")
        for linha in reversed(trecho.splitlines()):
            baixa = linha.lower()
            if "failed to allocate" in baixa or "cuda error" in baixa or "load failed" in baixa:
                return linha.strip()[:200]
    except Exception:
        pass
    return None


def etapa_modelo(modelo, resultados):
    """Etapa nao obrigatoria de carga do modelo; guarda o retorno em resultados['modelo_ok']."""
    def executar(ao_esperar):
        resultados["modelo_ok"] = carregar_modelo_com_tick(modelo, ao_esperar)
        return resultados["modelo_ok"]
    return executar


def executar_com_progresso(titulo, etapas, rotulo_ok="Concluido", resultados=None):
    """Mostra barra de progresso indicativa e executa as etapas em sequencia.

    etapas: lista de (descricao, limite_s, funcao, obrigatoria, msg_falha); funcao(ao_esperar) -> bool.
    Retorna True se todas as etapas obrigatorias deram certo.
    """
    total = len(etapas)
    with st.status(titulo, expanded=True) as status:
        barra = st.progress(0, text="0%")
        texto = st.empty()

        def mostrar(n, descricao, limite, decorrido):
            fracao = min(decorrido / limite, 0.95)
            pct = int((n + fracao) / total * 100)
            barra.progress(pct, text=f"{pct}%")
            texto.write(f"Etapa {n + 1} de {total} — {descricao} — {int(decorrido)} s decorridos")

        for n, (descricao, limite, funcao, obrigatoria, msg_falha) in enumerate(etapas):
            mostrar(n, descricao, limite, 0)
            ok = funcao(lambda decorrido, n=n, d=descricao, lim=limite: mostrar(n, d, lim, decorrido))
            if obrigatoria and not ok:
                status.update(label=msg_falha, state="error")
                return False
            pct = int((n + 1) / total * 100)
            barra.progress(pct, text=f"{pct}%")
        barra.progress(100, text="100%")
        if resultados is not None and resultados.get("modelo_ok") is False:
            status.update(label="Ligado, mas o modelo não carregou", state="error")
            st.warning("O modelo não carregou. A causa fica registrada em logs/ollama.log (aba Status, Logs).")
            linha_erro = ler_linha_erro_modelo()
            if linha_erro:
                st.caption(linha_erro)
        else:
            status.update(label=rotulo_ok, state="complete")
    return True


def tamanho_pasta(p):
    p = Path(p)
    if not p.exists():
        return "nao existe"
    total = sum(f.stat().st_size for f in p.rglob("*") if f.is_file())
    return f"{total / 1e9:.2f} GB"


# ---------------------------------------------------------------------- tela
cfg = ler_cfg()
if os.name != "nt":
    st.warning("Este painel foi feito para Windows. Algumas acoes nao vao funcionar aqui.")

st.title("🦙 Painel Ollama")
aba_painel, aba_chat, aba_modelos, aba_status = st.tabs(["Painel", "Chat", "Modelos", "Status"])

aviso_msg = st.session_state.pop("aviso", None)

# ------------------------------------------------------------------- PAINEL
with aba_painel:
    # Metricas e botoes de servidores: atualizados sozinhos a cada 2 s. As acoes demoradas
    # NAO rodam aqui: o clique grava st.session_state.acao e pede novo ciclo do app inteiro.
    @st.fragment(run_every=2)
    def bloco_servidores(aviso):
        ollama_on = porta_ativa(11434)
        webui_on = porta_ativa(8080)
        cfg_atual = ler_cfg()

        c1, c2, c3, c4 = st.columns(4)
        c1.metric("Ollama", "LIGADO" if ollama_on else "desligado")
        c2.metric("Open WebUI", "LIGADO" if webui_on else "desligado")
        c3.metric("Modelo padrao", cfg_atual["Modelo"])
        c4.metric("Contexto", cfg_atual["Contexto"])

        slot_aviso = st.empty()  # posicao fixa: com ou sem aviso o layout nao desloca
        if aviso:
            slot_aviso.info(aviso)

        st.subheader("Servidores")
        b1, b2, b3, b4 = st.columns(4)
        tudo_ligado = ollama_on and webui_on
        if b1.button("▶ Ligar tudo", type="primary", use_container_width=True,
                     disabled=tudo_ligado, help="Tudo já está ligado" if tudo_ligado else None):
            st.session_state.acao = "ligar_tudo"
            st.rerun(scope="app")
        if b2.button("🔄 Reiniciar Ollama", use_container_width=True,
                     disabled=not ollama_on, help=None if ollama_on else "Ollama desligado"):
            st.session_state.acao = "reiniciar_ollama"
            st.rerun(scope="app")
        nada_ligado = not (ollama_on or webui_on)
        if b3.button("⏹ Parar tudo", use_container_width=True,
                     disabled=nada_ligado, help="Nada está ligado" if nada_ligado else None):
            st.session_state.acao = "parar_tudo"
            st.rerun(scope="app")
        b4.link_button("🌐 Abrir chat (Open WebUI)", "http://localhost:8080", use_container_width=True,
                       disabled=not webui_on, help=None if webui_on else "Chat desligado")

    bloco_servidores(aviso_msg)

    area_acao = st.container()

    st.subheader("Contexto")
    opcoes = [4096, 8192, 16384, 32768]
    atual = cfg["Contexto"] if cfg["Contexto"] in opcoes else 16384
    novo = st.radio("Tamanho do contexto (tokens)", opcoes, index=opcoes.index(atual), horizontal=True,
                    help="Maior = aceita textos maiores, mas usa mais memoria e fica mais lento.")
    mesmo_contexto = novo == cfg["Contexto"]
    if st.button("Salvar e aplicar (reinicia o Ollama)", disabled=mesmo_contexto,
                 help="O contexto escolhido já é o atual" if mesmo_contexto else None):
        st.session_state.acao = "salvar_contexto"
        st.session_state.contexto_novo = int(novo)
        st.rerun()

# --------------------------------------------------------------------- CHAT
with aba_chat:
    modelos = listar_modelos()
    nomes = [m[0] for m in modelos]
    if not nomes:
        st.error("Nao consegui falar com o Ollama. Ligue-o na aba Painel e atualize a pagina.")
    else:
        idx = nomes.index(cfg["Modelo"]) if cfg["Modelo"] in nomes else 0
        modelo = st.selectbox("Modelo do chat", nomes, index=idx)
        if "mensagens" not in st.session_state:
            st.session_state.mensagens = []
        espaco_limpar = st.empty()

        for m in st.session_state.mensagens:
            with st.chat_message(m["role"]):
                st.markdown(m["content"])

        pergunta = st.chat_input("Digite sua mensagem")
        if pergunta:
            st.session_state.mensagens.append({"role": "user", "content": pergunta})
            with st.chat_message("user"):
                st.markdown(pergunta)
            with st.chat_message("assistant"):
                espaco = st.empty()
                texto = ""
                try:
                    fluxo = ollama.chat(model=modelo, messages=st.session_state.mensagens, stream=True)
                    for parte in fluxo:
                        texto += parte["message"]["content"] or ""
                        espaco.markdown(texto + "▌")
                    espaco.markdown(texto)
                except Exception as e:
                    texto = f"Erro: {e}"
                    espaco.error(texto)
            st.session_state.mensagens.append({"role": "assistant", "content": texto})

        # O botao fica acima da conversa (espaco reservado) e so e habilitado se houver mensagens.
        with espaco_limpar:
            if st.button("Limpar conversa", disabled=not st.session_state.mensagens,
                         help=None if st.session_state.mensagens else "Não há conversa para limpar"):
                st.session_state.mensagens = []
                st.rerun()

# ------------------------------------------------------------------ MODELOS
with aba_modelos:
    modelos = listar_modelos()
    if not modelos:
        st.warning("Ollama desligado ou sem modelos. Ligue-o na aba Painel.")
    else:
        st.subheader("Instalados")
        st.table({"Modelo": [m[0] for m in modelos], "Tamanho (GB)": [f"{m[1]:.2f}" for m in modelos]})

        nomes = [m[0] for m in modelos]
        escolhido = st.selectbox("Modelo padrao", nomes,
                                 index=nomes.index(cfg["Modelo"]) if cfg["Modelo"] in nomes else 0,
                                 key="padrao")
        ja_padrao = escolhido == cfg["Modelo"]
        if st.button("Definir como padrao", disabled=ja_padrao,
                     help="O modelo escolhido já é o padrão" if ja_padrao else None):
            cfg["Modelo"] = escolhido
            salvar_cfg(cfg)
            st.session_state.aviso = f"Modelo padrao: {escolhido}"
            st.rerun()

        st.subheader("Remover")
        r1, r2 = st.columns([3, 1])
        alvo = r1.selectbox("Modelo a apagar", nomes, key="apagar")
        sim = r2.checkbox("Confirmo")
        alvo_e_padrao = alvo == cfg["Modelo"]
        if alvo_e_padrao:
            st.caption("O modelo padrão não pode ser apagado. Definir outro como padrão antes.")
        if st.button("Apagar modelo", disabled=not (sim and not alvo_e_padrao)):
            try:
                ollama.delete(alvo)
                st.success(f"{alvo} removido.")
            except Exception as e:
                st.error(f"Erro: {e}")

    st.subheader("Baixar modelo novo")
    st.caption("Catalogo de modelos: https://ollama.com/library")
    novo_nome = st.text_input("Nome do modelo")
    ollama_ligado_modelos = porta_ativa(11434)
    if not ollama_ligado_modelos:
        motivo_baixar = "Ollama desligado"
    elif not novo_nome.strip():
        motivo_baixar = "Informar o nome do modelo (pressionar Enter após digitar)"
    else:
        motivo_baixar = None
    if st.button("Baixar", disabled=motivo_baixar is not None, help=motivo_baixar) and novo_nome.strip():
        barra = st.progress(0.0)
        info = st.empty()
        try:
            for p in ollama.pull(novo_nome.strip(), stream=True):
                total = getattr(p, "total", None)
                feito = getattr(p, "completed", None)
                if total and feito:
                    barra.progress(min(feito / total, 1.0))
                info.write(getattr(p, "status", "") or "")
            st.success("Download concluido.")
        except Exception as e:
            st.error(f"Erro: {e}")

# ------------------------------------------------------------------- STATUS
with aba_status:
    st.button("Atualizar")
    st.subheader("Modelo carregado (ideal: 100% na GPU)")
    try:
        ativos = ollama.ps().models
        if not ativos:
            st.write("Nenhum modelo carregado agora.")
        for m in ativos:
            tam = m.size or 0
            gpu = (m.size_vram or 0)
            pct = (gpu / tam * 100) if tam else 0
            ctx = getattr(m, "context_length", None)
            st.write(f"**{m.model}** | {tam / 1e9:.1f} GB | {pct:.0f}% GPU / {100 - pct:.0f}% CPU"
                     + (f" | contexto {ctx}" if ctx else ""))
    except Exception:
        st.write("Ollama desligado.")

    st.subheader("GPU")
    try:
        r = subprocess.run(["nvidia-smi", "--query-gpu=name,memory.used,memory.total,temperature.gpu",
                            "--format=csv"], capture_output=True, text=True, timeout=10)
        st.code(r.stdout.strip() or r.stderr.strip())
    except Exception as e:
        st.write(f"nvidia-smi indisponivel: {e}")

    st.subheader("Espaco em disco")
    if st.button("Calcular (pode demorar)"):
        st.write(f"Modelos Ollama: {tamanho_pasta(Path.home() / '.ollama')}")
        st.write(f"Open WebUI (programa): {tamanho_pasta(BASE / 'webui-env')}")
        st.write(f"Open WebUI (dados): {tamanho_pasta(BASE / 'webui-data')}")
        st.write(f"Streamlit: {tamanho_pasta(BASE / 'streamlit-env')}")

    st.subheader("Logs")
    for nome in ("ollama.log", "webui.log"):
        arq = LOGS / nome
        if arq.exists():
            with st.expander(nome):
                st.code(arq.read_text(encoding="utf-8", errors="ignore")[-4000:])

# ------------------------------------------------- ACOES DEMORADAS (fora do fragmento)
# A chave e removida ANTES de executar: se a execucao for interrompida por uma nova
# interacao, a acao nao e repetida (nao reinicia o Ollama de novo).
acao = st.session_state.pop("acao", None)
res_acao = {}  # resultados de etapas nao obrigatorias (ex.: modelo_ok)
if acao:
    with area_acao:
        if acao == "ligar_tudo":
            modelo_padrao = cfg["Modelo"]
            ok = executar_com_progresso("Ligando...", [
                ("Subindo Ollama...", LIMITE_OLLAMA_S,
                 lambda tick: ligar_ollama(cfg["Contexto"], tick), True,
                 "Ollama nao respondeu (veja logs/ollama.log)"),
                ("Carregando modelo na GPU...", TEMPO_REF_MODELO_S,
                 etapa_modelo(modelo_padrao, res_acao), False, None),
                ("Subindo Open WebUI (pode levar alguns minutos)...", LIMITE_WEBUI_S,
                 lambda tick: ligar_webui(tick), True,
                 "Open WebUI nao respondeu (veja logs/webui.log)"),
            ], rotulo_ok="Tudo ligado", resultados=res_acao)
            aviso_final = "Tudo ligado."
        elif acao in ("reiniciar_ollama", "salvar_contexto"):
            if acao == "salvar_contexto":
                ctx_novo = st.session_state.pop("contexto_novo", cfg["Contexto"])
                cfg["Contexto"] = ctx_novo
                salvar_cfg(cfg)
                aviso_final = f"Contexto {ctx_novo} aplicado."
            else:
                aviso_final = "Ollama reiniciado."
            modelo_padrao = cfg["Modelo"]
            ok = executar_com_progresso("Aplicando..." if acao == "salvar_contexto" else "Reiniciando Ollama...", [
                ("Subindo Ollama...", LIMITE_OLLAMA_S,
                 lambda tick: ligar_ollama(cfg["Contexto"], tick), True,
                 "Ollama nao respondeu (veja logs/ollama.log)"),
                ("Carregando modelo na GPU...", TEMPO_REF_MODELO_S,
                 etapa_modelo(modelo_padrao, res_acao), False, None),
            ], rotulo_ok=aviso_final, resultados=res_acao)
        elif acao == "parar_tudo":
            parar_webui()
            parar_ollama()
            ok = True
            aviso_final = "Ollama e Open WebUI desligados. VRAM liberada."
        else:
            ok = False
            aviso_final = None
    if ok and res_acao.get("modelo_ok") is not False:
        if acao != "parar_tudo":
            time.sleep(1.5)  # deixa a barra em 100% visivel antes de atualizar a tela
        st.session_state.aviso = aviso_final
        st.rerun()
    # Em falha, a tela nao e recarregada: o estado de erro da barra permanece visivel.
