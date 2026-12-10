# Arquivos de gerenciamento do Ollama local (buscaTR)

Arquivos personalizados usados para operar a IA local (Ollama + Open WebUI) no Windows.

| Arquivo | Função |
|---|---|
| `menu.bat` | Menu em texto: inicia/para Ollama e chat, mostra status |
| `painel.bat` | Abre o painel Streamlit (`app.py`) |
| `app.py` | Painel: status, tamanho do contexto, modelo |
| `config.json` | Modelo e janela de contexto (32768) |
| `SHA256.txt` | Somas de verificação dos arquivos |

Uso: copiar os arquivos para a pasta do Ollama local (a mesma onde ficam `streamlit-env` e `webui-env`) e abrir `menu.bat`.
Passo a passo completo: `docs/entregas/Documentacao_Assistente_IA_Local_UnDF_REV02.pdf`.

Observação: a internet é necessária só para instalar e baixar o modelo. O funcionamento 100% sem rede ainda não foi testado pela equipe.
