# KD5 Remote — controle remoto iOS para Mecool KD5

App nativo em Swift/SwiftUI (iOS 16+) para controlar o **Mecool KD5 (Android TV 11)** pelo iPhone, com pareamento dentro do app pelo código de 6 caracteres mostrado na TV.

Você **não precisa de Mac**: o app é compilado num Mac na nuvem (GitHub Actions, grátis em repositório público) e instalado pelo seu **Windows** com o seu próprio Apple ID.

> ⚠️ **Nunca envie sua senha do Apple ID para mim ou para qualquer pessoa/site.** A senha só é digitada por você, no seu computador, na ferramenta de instalação baixada do site oficial.

## O que o app faz

- Procura o KD5 na rede Wi-Fi (Bonjour/mDNS) ou pareia pelo IP manual.
- Pareamento real do protocolo Android TV Remote v2 (porta 6467) e controle pela porta 6466, com certificado próprio gerado no iPhone e guardado no Keychain.
- Setas, OK (toque longo também), voltar, início, menu, volume, mudo, play/pause, anterior/próximo, retroceder/avançar, power, configurações, busca.
- Atalhos para abrir YouTube, Netflix, Prime Video, Disney+, Spotify e Globoplay.
- Campo para enviar texto (buscas), apagar e Enter.
- Reconecta no aparelho salvo sem parear de novo.

## Passo 1 — Criar o repositório no GitHub

1. Crie uma conta gratuita em <https://github.com> (se ainda não tiver).
2. Clique em **New repository**, dê um nome (ex.: `kd5-remote-ios`), deixe **Public** (o build em Mac na nuvem é gratuito em repositório público) e clique em **Create repository**.
3. Na página do repositório vazio, clique em **uploading an existing file**.
4. Descompacte o ZIP deste projeto no Windows, selecione **todos os arquivos e pastas de dentro** (incluindo a pasta oculta `.github`) e arraste para a página. Se o Windows não mostrar `.github`, ative **Exibir > Itens ocultos** no Explorador de Arquivos.
5. Clique em **Commit changes**.

> Alternativa: instalar o GitHub Desktop oficial (<https://desktop.github.com>) e publicar a pasta por ele.

## Passo 2 — Gerar o IPA no GitHub Actions

1. No repositório, abra a aba **Actions**.
2. Se aparecer um aviso, clique em **I understand my workflows, enable them**.
3. Clique em **Build iOS (IPA não assinado)** e depois em **Run workflow** > **Run workflow**.
4. Espere terminar (alguns minutos). Clique na execução concluída e baixe o artifact **KD5Remote-unsigned-ipa**.
5. Dentro do ZIP baixado está o arquivo `KD5Remote-unsigned.ipa`. Guarde ele no Windows.

Se o build falhar, abra a etapa que ficou vermelha, copie a mensagem de erro e me mande aqui no chat que eu corrijo o código.

## Passo 3 — Instalar no iPhone pelo Windows

Use **uma** destas ferramentas conhecidas, sempre baixada do site oficial:

- **AltStore** — <https://altstore.io> (instale o AltServer no Windows; ele renova o app pelo Wi-Fi quando o PC está ligado na mesma rede)
- **SideStore** — <https://sidestore.io> (configuração inicial com o PC uma vez; depois renova pelo próprio iPhone)
- **Sideloadly** — <https://sideloadly.io> (instalação direta pelo cabo; repetir a cada expiração)

Resumo do processo (AltStore/Sideloadly):

1. Instale no Windows o **iTunes** e o **iCloud** da Apple (versões do site da Apple, não da Microsoft Store, se a ferramenta pedir).
2. Conecte o iPhone ao PC com o cabo e toque em **Confiar** no iPhone.
3. Abra a ferramenta, selecione o arquivo `KD5Remote-unsigned.ipa` e entre com **seu Apple ID** (digitado só na ferramenta, no seu PC). Se pedir, use uma senha específica de app gerada em <https://account.apple.com>.
4. Aguarde a instalação terminar.

### Primeira abertura no iPhone

1. Se aparecer “Desenvolvedor não confiável”, vá em **Ajustes > Geral > VPN e Gerenciamento de Dispositivo**, toque no seu Apple ID e em **Confiar**.
2. Se o iOS pedir **Modo Desenvolvedor**: **Ajustes > Privacidade e Segurança > Modo Desenvolvedor**, ative e reinicie o iPhone quando ele pedir.
3. Abra o **KD5 Remote** e permita o acesso à **rede local** quando o iOS perguntar (sem isso ele não enxerga a TV).

### Expiração com Apple ID gratuito

- Com Apple ID gratuito, o app instalado assim **expira em 7 dias**. Depois disso ele não abre até você renovar/reinstalar pela ferramenta (AltStore/SideStore renovam sozinhos nas condições acima).
- Também há limite de **3 apps** instalados desse jeito ao mesmo tempo.
- Isso é regra da Apple para contas gratuitas, não do app. Conta paga do Apple Developer (US$ 99/ano) estende para 1 ano, mas **não é necessária** para usar.

## Passo 4 — Parear com o KD5

1. Ligue a TV no KD5 e deixe o iPhone no **mesmo Wi-Fi** do KD5 (evite rede de convidado/5 GHz isolada se o KD5 estiver em outra).
2. Abra o **KD5 Remote**. Ele procura aparelhos automaticamente; toque em **Parear** ao lado do KD5.
   - Se não aparecer: digite o **IP do KD5** (na TV: Configurações > Rede, ou na lista do roteador) e toque em **Parear com a TV**.
3. Um código de **6 caracteres** aparece na TV. Digite no app e toque em **Confirmar código**.
4. Pronto: o app conecta e mostra o controle. Nas próximas vezes, use **Conectar** (não precisa parear de novo).

## Problemas comuns

- **Não encontra o KD5**: confira o mesmo Wi-Fi, permissão de rede local do app (Ajustes > KD5 Remote) e tente pelo IP. Alguns roteadores bloqueiam descoberta entre aparelhos (isolamento de cliente/AP isolation).
- **Código incorreto**: digite exatamente como está na TV (letras A–F e números). Se a tela do código sumir, cancele e pareie de novo.
- **Conecta mas não controla**: feche e abra o app, toque em Desconectar/Conectar. Confira se o KD5 não trocou de IP (IP fixo/reserva no roteador ajuda).
- **Certificado da TV mudou**: acontece se o KD5 for resetado. No app, use **Apagar pareamento salvo** e pareie de novo.
- **App parou de abrir depois de ~7 dias**: expirou a assinatura gratuita; renove/reinstale pelo Windows.
- **Power não liga a TV**: pelo protocolo, o power costuma desligar/standby; ligar de novo pode depender do HDMI-CEC da TV ou do botão físico.

## Estrutura do projeto

- `KD5Remote/` — código Swift/SwiftUI (interface, descoberta Bonjour, TLS mútuo, protocolo protobuf manual, certificado no Keychain).
- `KD5RemoteTests/` — testes unitários de protobuf, framing, secret e key codes.
- `project.yml` — descrição do projeto para o XcodeGen gerar o `.xcodeproj` no runner.
- `.github/workflows/build-ios.yml` — build em Mac na nuvem gerando o IPA não assinado.

## Segurança e limitações

- O certificado do app é gerado **no seu iPhone, por instalação**, e a chave privada fica no Keychain. Nenhum certificado compartilhado vem no código.
- Depois do pareamento, o app fixa (pinning) a impressão digital do certificado da TV e recusa conectar se ela mudar.
- Projeto independente, sem afiliação com Google, Mecool ou Apple. O protocolo Android TV Remote v2 não é oficialmente documentado; a implementação segue o comportamento conhecido do serviço.
- Ainda **não foi testado num KD5/iPhone reais** — se algo falhar, me mande a mensagem de erro exata (e, se for build, o log da etapa vermelha do Actions).
