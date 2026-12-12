# Baroni's optimization

Otimizador de PC para **Windows 10 e 11**, com interface em português. Cada ajuste é uma **chave liga/desliga**, e todos podem ser desfeitos.

## Como usar

1. Extraia o `.zip` numa pasta, por exemplo `C:\BaronisOptimization`.
2. Dê **dois cliques em `Iniciar.bat`** e clique em **Sim** quando o Windows pedir permissão de administrador.
3. Ligue as chaves que quiser e clique em **Aplicar alterações**. Antes da primeira alteração, o app cria sozinho um **ponto de restauração** do Windows.
4. Reinicie o PC quando o app sugerir (alguns ajustes só valem depois de reiniciar).

> Se o Windows mostrar "O Windows protegeu o computador", clique em **Mais informações → Executar assim mesmo**. Se o arquivo vier bloqueado: botão direito no `.zip` → Propriedades → marque **Desbloquear** antes de extrair.

## Abas

| Aba | O que faz |
|---|---|
| **Início** | Resumo e o botão "Marcar todos os ajustes recomendados". |
| **Limpeza** | Temporários do usuário e do Windows, **lixeira**, cache do Windows Update, Otimização de Entrega, miniaturas, relatórios de erro, dumps de memória e telemetria já coletada. Opcional: cache de shaders e limpeza DISM. Mostra quanto espaço foi liberado. |
| **Aplicativos** | Lista os apps de fábrica instalados, cada um com uma chave. **Pergunta antes de desinstalar**. Apps que o Windows não deixa remover aparecem em **"Não foi removido (o Windows recusou)"**. WebView2, Microsoft Store e componentes do sistema são protegidos e nunca aparecem. |
| **Jogos e desempenho** | Gravação em segundo plano (Game Bar) desligada, sobreposição NVIDIA / Instant Replay desligados, agendamento de GPU ativado, plano **Alto desempenho**, Modo de Jogo, prioridade de CPU/GPU para jogos. Opcional: aceleração do mouse e efeitos visuais. |
| **Privacidade e anúncios** | Anúncios e apps sugeridos, telemetria e tarefas de coleta zeradas, experiências personalizadas, histórico de atividades, pesquisa na web no Iniciar, Copilot/Recall e Widgets. |
| **Serviços** | Pesquisa do Windows, serviços extras da NVIDIA, Akko, sincronização, diagnóstico, Radmin VPN, tarefas do OneDrive apagadas (com cópia de segurança). |
| **Windows Update** | Bloqueia atualização automática (e reinício automático), impede o Windows de trocar o driver da placa de vídeo, desliga o envio P2P de atualizações. Opcional: não atualizar apps da Store sozinho. |
| **Inicialização** | Liga/desliga programas que abrem com o Windows (igual ao Gerenciador de Tarefas). |
| **Restaurar** | Desfaz tudo que o app alterou, cria ponto de restauração, abre a Restauração do Sistema e a pasta de logs. |

## Segurança e como desfazer

- **Ponto de restauração** automático antes da primeira alteração e antes de desinstalar apps.
- O app guarda o **valor original** de cada item de registro, serviço, tarefa e plano de energia em `C:\ProgramData\BaronisOptimization\estado.json`. Para desfazer um ajuste, **desligue a chave e clique em Aplicar**. Para desfazer tudo: aba **Restaurar → Desfazer tudo**.
- Tarefas do OneDrive apagadas ficam salvas em `C:\ProgramData\BaronisOptimization\tarefas-removidas` e são recriadas ao desfazer.
- Apps desinstalados podem ser instalados de novo pela Microsoft Store.
- Log de tudo que foi feito: `C:\ProgramData\BaronisOptimization\log-AAAA-MM-DD.txt`.

## Observações importantes

- **Windows Update bloqueado**: o Windows para de atualizar sozinho, mas você ainda pode (e deve, de vez em quando) atualizar manualmente em Configurações → Windows Update. No **Windows Home** a Microsoft pode ignorar parte desse bloqueio.
- **Sobreposição NVIDIA**: o app desliga o serviço "NVIDIA LocalSystem Container", que mantém a sobreposição e o Instant Replay. O driver e o Painel de Controle NVIDIA continuam funcionando. Se o NVIDIA app voltar a ligar o Instant Replay, desligue também em Alt+Z → Configurações.
- **Radmin VPN e Akko**: ficam desligados. Para usar, desligue a chave correspondente e clique em Aplicar (ou abra o programa manualmente).
- **Serviços de diagnóstico**: enquanto estiverem desligados, o "Solucionar problemas" do Windows não funciona.
- **Pesquisa do Windows**: a busca do Iniciar continua funcionando, só fica mais lenta para procurar dentro do conteúdo de arquivos.
- Os ajustes de usuário valem para a conta que abriu o app. Abra o app na sua própria conta (sendo administrador).

## Gerar um .exe (opcional)

No Windows, clique com o botão direito em `build-exe.ps1` → **Executar com o PowerShell**. Ele instala o módulo gratuito `ps2exe` e gera `BaronisOptimization.exe` (já pede administrador sozinho). Alguns antivírus desconfiam de executáveis gerados pelo ps2exe; se isso acontecer, use o `Iniciar.bat`, que faz exatamente a mesma coisa.

## Arquivos

- `BaronisOptimization.ps1`: o aplicativo (PowerShell + WPF, sem instalar nada).
- `Iniciar.bat`: abre o app como administrador.
- `build-exe.ps1`: gera o `.exe` opcional.
