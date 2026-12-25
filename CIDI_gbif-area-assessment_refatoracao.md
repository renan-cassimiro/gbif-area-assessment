# CIDI — Refatoração do gbif-area-assessment

> **Status:** especificação consolidada para implementação  
> **Versão:** 1.1  
> **Data:** 2026-12-24  
> **Linguagem:** R  
> **Responsável científico:** Renan Cassimiro Brito

## 1. Objetivo

Refatorar o projeto `gbif-area-assessment` para torná-lo mais simples, legível, auditável e reutilizável, preservando as funcionalidades científicas e operacionais existentes que foram aprovadas para continuidade.

A refatoração deve manter dois fluxos independentes:

1. **Assessment:** consulta o GBIF por área de estudo, mantém a resposta bruta em cache e produz caracterizações, métricas, mapas, camadas espaciais, relatórios e, opcionalmente, arquivos Darwin Core.
2. **Raster filtering:** utiliza dados de cache já existentes, aplica filtros posteriores à recuperação, compara perfis antes/depois e produz seus próprios produtos. Não consulta o GBIF e não modifica o cache de origem.

O projeto é uma ferramenta descritiva de avaliação da disponibilidade e das características dos registros de ocorrência associados a áreas de estudo. Não deve ser convertido em ferramenta de inferência ecológica, estimativa de riqueza verdadeira, correção de viés, rarefação ou modelagem.

A refatoração estrutural não deve alterar fórmulas, métricas, critérios científicos, filtros, unidades, CRS, regras de seleção ou conteúdo dos produtos, exceto pelas correções de bugs e regras funcionais explicitamente aprovadas neste documento.

## 2. Escopo

### 2.1 Incluído

- Refatoração dos fluxos Assessment e Raster filtering, mantendo dois orquestradores independentes.
- Dois arquivos YAML completos e independentes, um para cada fluxo.
- Remoção da CLI e de opções de execução por argumentos.
- Carregamento explícito dos módulos necessários, sem carregamento indiscriminado de todos os arquivos de `R/`.
- Simplificação da organização do código por responsabilidades e redução de abstrações desnecessárias.
- Validação estrita das configurações.
- Manutenção das funcionalidades, produtos e regras existentes descritos neste CIDI.
- Correção dos bugs aprovados, incluindo o novo bug de execução com múltiplas áreas.
- Consolidação dos metadados de execução e adequação dos logs e da documentação aos padrões do projeto.
- Revisão dos testes existentes para que sejam independentes da CLI e do carregamento global.
- Preservação das otimizações de processamento já presentes na versão analisada.

### 2.2 Fora do escopo

- Implementar novas otimizações de desempenho identificadas por análise estática.
- Implementar benchmarks ou campanhas de profiling nesta refatoração.
- Alterar métodos científicos, fórmulas, métricas, filtros ou critérios de inclusão além das regras aprovadas.
- Adicionar filtros de qualidade ou novos tipos de filtros ainda não especificados.
- Adicionar suporte a novos formatos, APIs, serviços ou fontes de dados.
- Adotar CLI avançada, empacotamento ou arquitetura de plugins.
- Implementar paralelismo, processamento em blocos adicional ou novos mecanismos de cache/retomada.
- Ampliar o escopo dos relatórios ou dos produtos existentes.

### 2.3 Premissas e limitações

- O projeto é implementado em R e utiliza GBIF por meio de `rgbif`.
- A aquisição de dados deve ocorrer exclusivamente pelo mecanismo de download do GBIF (`occ_download`). Não haverá opção de consulta `search` (`occ_data`) no produto refatorado.
- O pipeline não deve impor um limite artificial de quantidade de registros por configuração. A intenção é recuperar todos os registros correspondentes aos predicados submetidos ao GBIF, sujeitos às condições e limitações operacionais do serviço.
- O fluxo Raster filtering deve funcionar a partir de entradas de cache válidas, sem exigir uma execução recente do Assessment.
- A execução técnica bem-sucedida não constitui, por si só, validação científica dos resultados.
- As otimizações já introduzidas no processamento pós-download, nas métricas e na geração de eventos devem ser preservadas.
- Os gargalos apontados na análise estática são hipóteses a investigar futuramente, não problemas de desempenho medidos.

## 3. Dados e fontes

| Item | Descrição |
|---|---|
| Fonte/provedor | Global Biodiversity Information Facility (GBIF). |
| Dados | Registros de ocorrência obtidos por download (`occ_download`), incluindo downloads de datasets do tipo `SAMPLING_EVENT` quando configurados. |
| Cobertura | Definida pelas geometrias das áreas e pelos filtros configurados em cada execução. |
| Formato de aquisição | Download GBIF no formato atualmente suportado pelo fluxo, importado pelo `rgbif`. |
| Acesso | API GBIF por `rgbif`; credenciais necessárias ao download devem ser fornecidas por variáveis de ambiente, não armazenadas no YAML. |
| Restrições | Sujeito às regras, disponibilidade, limites operacionais e condições de uso do GBIF. O pipeline não deve configurar truncamento próprio por número máximo de registros. |
| Papel no Assessment | Fonte primária dos registros a serem caracterizados. |
| Papel no Raster filtering | Não há consulta à fonte. O fluxo consome somente entradas de cache produzidas anteriormente. |
| Entradas espaciais | GeoPackage com áreas de estudo ou polígono produzido pelo modo interativo de desenho. |
| Entrada do filtro raster | Raster categórico utilizado pelo filtro espacial já implementado, atualmente restrito às condições de CRS e valores especificadas no projeto. |
| Produtos intermediários | Cache de registros e metadados por área; tabelas e objetos intermediários necessários à geração dos produtos. |

Dados de entrada, dados auxiliares, cache e produtos intermediários devem ser identificados separadamente nos metadados da execução. Dados originais não devem ser sobrescritos.

## 4. Método e fluxo de processamento

### 4.1 Fluxo geral

**Assessment**

1. Carregar e validar o YAML completo do Assessment.
2. Resolver os caminhos relativos a partir da raiz do projeto.
3. Carregar explicitamente as funções necessárias.
4. Ler as áreas de estudo de GeoPackage ou iniciar o desenho interativo, conforme configuração.
5. Preparar a consulta GBIF com os predicados espaciais e filtros tipados configurados.
6. Consultar exclusivamente por `occ_download`; acompanhar o pedido, baixar e importar os dados, retomando um pedido pendente válido quando aplicável.
7. Ler cache válido quando habilitado e permitido pela configuração; caso contrário, executar o download e persistir o cache.
8. Validar tecnicamente os registros, converter para representação espacial e associar registros às áreas quando aplicável. No modo download, preservar a regra existente de não repetir a verificação ponto-no-polígono que já foi aplicada pelo predicado espacial GBIF.
9. Calcular métricas descritivas por área e, quando houver mais de uma área, métricas de comparação.
10. Gerar tabelas, camadas espaciais, mapas, gráficos, relatório PDF e, quando habilitado, Darwin Core Archive.
11. Registrar logs, configuração efetiva e um único arquivo de metadados da execução.

**Raster filtering**

1. Carregar e validar o YAML completo do Raster filtering.
2. Resolver caminhos relativos a partir da raiz do projeto.
3. Carregar explicitamente as funções necessárias.
4. Identificar as entradas por execução anterior ou por diretórios de cache explicitamente informados, conforme as modalidades existentes.
5. Validar estrutura, metadados, chaves e integridade das entradas; tratá-las como somente leitura.
6. Construir os perfis bruto e pré-filtro, aplicar os filtros habilitados e construir o perfil pós-filtro.
7. Calcular métricas e comparações pertinentes, gerar tabelas, camadas, mapas, gráficos, relatório PDF e, quando habilitado, Darwin Core Archive.
8. Verificar que as entradas de cache não foram modificadas.
9. Registrar logs, configuração efetiva e um único arquivo de metadados da execução.

O fluxo Raster filtering não pode iniciar consulta GBIF, criar ou atualizar entradas de cache de origem, nem depender da presença de uma execução Assessment recente quando receber diretórios de cache válidos explicitamente.

### 4.2 Regras e decisões metodológicas

#### Aquisição GBIF

- Remover o caminho `search` baseado em `rgbif::occ_data()` e manter exclusivamente `download` baseado em `rgbif::occ_download()`.
- Remover do código, da validação e dos YAMLs os parâmetros exclusivos de `search`, incluindo `max_records`, `page_size`, paginação, combinações de filtros e limites de WKT específicos desse caminho.
- Não oferecer parâmetro equivalente que limite artificialmente a quantidade de registros baixados pelo pipeline.
- Manter parâmetros operacionais que continuam pertinentes ao download, como tempo de espera, intervalo de polling, tentativas e espera entre tentativas, quando já suportados.
- Manter retomada de download pendente, com validação prévia da estrutura e da chave do pedido.
- Manter filtros tipados suportados pelo fluxo de download. Não introduzir argumentos genéricos de `occ_data()` ou predicados `OR`/`NOT` que não estejam implementados e especificados.
- Preservar a identificação do download, DOI, contagem retornada e proveniência disponíveis no GBIF.

#### Filtros temporais

Para os filtros de tipo data `eventDate` e `lastInterpreted`:

- Aceitar exclusivamente o formato `yyyy-mm-dd`.
- Validar se a data existe no calendário; por exemplo, `2020-02-30` deve ser rejeitada.
- Para intervalos, exigir os dois limites.
- Rejeitar intervalo cujo limite inicial seja posterior ao limite final.
- Rejeitar formatos parciais como `2020` e `2020-05`.
- Não aplicar essa regra aos filtros numéricos distintos `year` e `month`.

#### Entrada de áreas

Preservar os modos existentes:

- **GeoPackage:** aceitar geometrias `POLYGON` e `MULTIPOLYGON` com CRS definido; manter seleção de camada quando necessária, identificação de áreas, transformação para EPSG:4326, política configurada para geometrias inválidas e aviso para sobreposições.
- **Desenho interativo:** preservar o desenho de polígono e sua persistência no local previsto pelo projeto. O diretório de destino deve ser criado automaticamente quando não existir.

#### Validação e métricas

- Preservar a validação técnica dos registros, incluindo coordenadas ausentes/inválidas/fora da faixa e duplicatas de `gbifID` por área, conforme implementação existente.
- Preservar a distinção entre registros recuperados, registros tecnicamente válidos, registros associados às áreas e registros após filtros posteriores.
- Preservar métricas de registros, densidade, cobertura espacial, concentração, métricas taxonômicas, métricas temporais e comparação entre áreas.
- Preservar o tratamento atual de áreas sem registros, contagens e motivos de remoção.
- Preservar a construção de eventos de amostragem e suas métricas conforme o comportamento existente.
- Não alterar fórmulas, denominadores, critérios de agrupamento, tratamento de ausências, unidades, CRS ou interpretação das métricas durante a refatoração, salvo correções explicitamente descritas neste CIDI.

#### Filtragem posterior

- Preservar o filtro espacial por raster categórico implementado.
- Preservar as regras atuais de CRS, extração, valores aceitos, classificação dos motivos de remoção e criação de campo derivado.
- Não implementar filtros de qualidade, múltiplos rasters, intervalos/limiares, rótulos categóricos ou combinações AND/OR nesta refatoração.
- Preservar os perfis bruto, pré-filtro e pós-filtro e a comparação entre eles.

#### Cache e retomada

- Preservar cache por área, identidade determinística da consulta, metadados por entrada e arquivamento de versões anteriores, conforme comportamento existente.
- Atualizar a identidade/esquema do cache para refletir a remoção definitiva de `search` e dos parâmetros associados. Entradas antigas incompatíveis não devem ser interpretadas silenciosamente como equivalentes ao novo esquema; a estratégia de invalidação ou incompatibilidade deve ser explícita e registrada.
- Preservar a retomada de downloads pendentes. Um arquivo `download_pending.yaml` inválido, malformado ou com chave inconsistente deve interromper a retomada com mensagem clara; não iniciar automaticamente uma nova consulta como fallback silencioso.
- A persistência do cache deve verificar explicitamente o sucesso das operações de gravação e movimentação, evitando declarar válida uma entrada incompleta.
- O Raster filtering deve consumir o cache em modo somente leitura.

#### Saídas

Preservar os formatos e produtos existentes: GeoPackage, GeoParquet, tabelas CSV, Darwin Core Archive, mapas, gráficos e relatórios PDF. Não criar uma camada universal de exportação; compartilhar apenas operações comuns reais entre formatos.

### 4.3 Parâmetros científicos

Os parâmetros científicos e analíticos já existentes devem ser mantidos com seus significados, valores e unidades. A refatoração não deve criar novos parâmetros para decisões que não precisem variar entre execuções.

| Grupo | Parâmetros existentes a preservar | Observação |
|---|---|---|
| Áreas | Modo de entrada, caminho/camada, coluna identificadora, correção de geometria inválida | Não alterar a interpretação das áreas. |
| Filtros GBIF | Filtros tipados atualmente suportados | Datas `eventDate` e `lastInterpreted` passam a aceitar somente `yyyy-mm-dd`. |
| Download | Espera máxima, intervalo de polling, tentativas, espera entre tentativas, retenção opcional do ZIP | Remover parâmetros exclusivos de `search`. |
| Cache | Habilitação, diretório, uso de cache existente, atualização forçada | Preservar semântica atual, atualizando a identidade do esquema. |
| Análise | Tamanho da célula de densidade, `top_n`, limiar de baixa cobertura, CRS métrico, limite de pontos em mapas | Preservar valores e interpretação. |
| Raster filtering | Caminhos de entrada, raster, valores aceitos, parâmetros de análise | Preservar comportamento atual do filtro raster. |
| Saídas | Diretório, formato espacial, camada de registros, Darwin Core, rótulo de execução | Preservar opções existentes. |

Os YAMLs de exemplo devem ser atualizados para não conter `method`, `max_records`, `page_size` ou outros parâmetros que existiam exclusivamente para `search`. O método de aquisição deixa de ser uma escolha configurável: é sempre download.

## 5. Produtos esperados

| Produto | Conteúdo | Formato | Organização | Requisitos |
|---|---|---|---|---|
| Cache GBIF | Registros brutos por área e metadados da consulta | RDS + YAML | Diretório identificado pela chave do cache | Integridade validada; Raster filtering não modifica. |
| Tabelas de Assessment | Recuperação, validação, métricas e comparações | CSV | Diretório da execução | Preservar colunas e semântica existentes. |
| Tabelas de Raster filtering | Contagens, remoções, perfis e métricas antes/depois | CSV | Diretório da execução | Preservar rastreabilidade das entradas. |
| Camadas espaciais | Áreas, registros e densidade, conforme fluxo e configuração | GeoPackage ou GeoParquet | Diretório de produtos espaciais | Preservar CRS, atributos e convenções existentes. |
| Darwin Core Archive | Ocorrências, metadados EML e proveniência | ZIP | Diretório `darwincore/` | Opcional; preservar mapeamentos e regras existentes. |
| Mapas e gráficos | Visualizações espaciais, temporais, taxonômicas e comparativas | Imagens incluídas nos relatórios e/ou arquivos | Diretório de figuras/relatórios | Preservar conteúdo e interpretação. |
| Relatório Assessment | Resumo da execução, áreas, consulta, métricas, comparação e limitações | PDF | Diretório da execução | Preservar relatório existente. |
| Relatório Raster filtering | Entradas, filtros, contagens, perfis, resultados e limitações | PDF | Diretório da execução | Preservar relatório existente. |
| Log | Eventos, avisos, erros e tempos por etapa | TXT/log | Diretório da execução | Terminal e arquivo com registro equivalente. |
| Configuração efetiva | YAML completo realmente utilizado | YAML | Diretório da execução | Uma cópia por execução. |
| Metadados da execução | Identificação, configuração, fontes, produtos, status, ambiente, Git e tempos | YAML ou formato textual estruturado único | Diretório da execução | Um único arquivo de metadados por execução. |

A configuração efetiva é um artefato separado e obrigatório; não deve ser confundida com o arquivo único de metadados. Metadados próprios de cada entrada de cache podem continuar existindo, pois não são metadados de execução.

Não sobrescrever entradas originais nem resultados de execuções anteriores sem controle explícito. Preservar as convenções atuais de nomes e diretórios sempre que possível; mudanças necessárias devem ser documentadas no README.

## 6. Requisitos funcionais

| ID | Requisito | Prioridade | Critério de aceitação |
|---|---|---|---|
| RF-01 | Manter dois fluxos independentes: Assessment e Raster filtering. | Obrigatório | Cada fluxo possui ponto de entrada e configuração próprios; nenhum depende da execução imediata do outro. |
| RF-02 | Assessment deve adquirir dados exclusivamente por `occ_download`. | Obrigatório | Não há caminho executável de `occ_data`/`search` nem opção de método nos YAMLs. |
| RF-03 | Remover limites artificiais de quantidade de registros configurados pelo pipeline. | Obrigatório | `max_records` e parâmetros de paginação/search não aparecem em configuração, validação ou fluxo de download. |
| RF-04 | Manter os filtros GBIF tipados atualmente suportados no download. | Obrigatório | Testes verificam construção e validação dos predicados aceitos. |
| RF-05 | Aceitar somente datas `yyyy-mm-dd` em `eventDate` e `lastInterpreted`. | Obrigatório | Datas válidas são aceitas; formatos parciais, datas impossíveis e intervalos invertidos/incompletos são rejeitados. |
| RF-06 | Preservar entrada de áreas por GeoPackage e desenho interativo. | Obrigatório | Ambos os modos funcionam e mantêm regras de geometria, CRS e identificação. |
| RF-07 | Preservar cache GBIF e sua rastreabilidade. | Obrigatório | Chave, metadados, leitura, gravação e arquivamento funcionam; esquema antigo incompatível é tratado explicitamente. |
| RF-08 | Preservar retomada de downloads pendentes com validação. | Obrigatório | Pedido válido é retomado; arquivo inválido ou chave inconsistente gera erro claro sem novo pedido automático. |
| RF-09 | Tornar persistência do cache verificável. | Obrigatório | Falhas de gravação/movimentação impedem que a entrada seja considerada válida. |
| RF-10 | Preservar validação técnica e associação de registros às áreas. | Obrigatório | Testes verificam motivos e contagens de remoção e registros resultantes. |
| RF-11 | Preservar métricas taxonômicas, espaciais, temporais, de eventos e comparação entre áreas. | Obrigatório | Resultados são equivalentes aos da versão de referência para dados de teste, respeitando as correções aprovadas. |
| RF-12 | Preservar filtro espacial por raster e perfis pré/pós-filtro. | Obrigatório | Testes verificam seleção, motivos de remoção, atributos e contagens. |
| RF-13 | Raster filtering deve consumir cache em modo somente leitura e não consultar GBIF. | Obrigatório | Teste com GBIF indisponível confirma que Raster filtering conclui a partir de cache válido; hash/estado das entradas permanece inalterado. |
| RF-14 | Preservar GeoPackage, GeoParquet, CSV, Darwin Core, mapas, gráficos e PDFs. | Obrigatório | Produtos habilitados são gerados e validados estruturalmente. |
| RF-15 | Validar estritamente os YAMLs. | Obrigatório | Chaves obrigatórias, tipos, domínios e chaves desconhecidas são verificados em todos os níveis; nenhum valor inválido é ignorado ou corrigido silenciosamente. |
| RF-16 | Executar ambos os fluxos pelo mesmo ponto de entrada entre IDE e terminal, sem CLI avançada. | Obrigatório | Execução funciona com seleção explícita da configuração e independentemente do diretório de trabalho atual. |
| RF-17 | Carregar explicitamente apenas as funções/módulos necessários a cada fluxo. | Obrigatório | Não existe carregamento indiscriminado de todos os arquivos de `R/`; dependências são visíveis nos pontos de entrada/orquestradores. |
| RF-18 | Compartilhar somente funções comuns reais entre os fluxos. | Obrigatório | Não é criada terceira camada de orquestração nem infraestrutura genérica sem necessidade. |
| RF-19 | Corrigir o desenho interativo para criar diretório de saída ausente. | Obrigatório | Desenho funciona quando `data/input` ainda não existe. |
| RF-20 | Corrigir o tratamento de intervalos de datas para a regra ISO estrita. | Obrigatório | A validação atende integralmente à regra de RF-05. |
| RF-21 | Corrigir a execução com múltiplas áreas que referencia objeto removido. | Obrigatório | O ramo de múltiplas áreas não acessa `v` após sua remoção; registros removidos são agregados usando o objeto ainda disponível. |
| RF-22 | Consolidar metadados de cada execução em um único arquivo. | Obrigatório | Cada execução possui exatamente um arquivo de metadados que reúne os campos mínimos da seção 9.6. |
| RF-23 | Emitir logs em terminal e arquivo com tempos por etapa e duração total. | Obrigatório | Logs contêm eventos equivalentes e tempos das etapas. |
| RF-24 | Preservar as otimizações já existentes no processamento pós-download, métricas e eventos. | Obrigatório | Revisão de código confirma que a refatoração não reintroduz cópias, agregações ou operações sabidamente removidas pelas otimizações já incorporadas; equivalência funcional é testada. |
| RF-25 | Documentar execução, configuração, produtos e funções reutilizáveis. | Obrigatório | README atualizado e funções reutilizáveis documentadas com Roxygen2. |
| RF-26 | Manter testes independentes de CLI e carregamento global. | Obrigatório | Os testes podem executar diretamente e carregar somente dependências necessárias. |

### 6.1 Correções de bugs aprovadas

As correções abaixo foram aprovadas pelo responsável do projeto e devem ser tratadas como alterações funcionais explícitas, separadas da refatoração estrutural:

| ID | Problema | Correção requerida |
|---|---|---|
| BUG-01 | Validação de intervalos de data aceitava precisões diferentes e não comparava adequadamente os limites. | Substituir a regra por validação estrita `yyyy-mm-dd`, data de calendário válida, dois limites obrigatórios e início não posterior ao fim. |
| BUG-02 | O utilitário de desenho pode falhar quando o diretório de entrada/destino não existe. | Criar o diretório necessário antes de gravar o GeoPackage. |
| BUG-03 | Chaves desconhecidas em níveis internos da configuração podem ser ignoradas. | Rejeitar chaves desconhecidas em todos os níveis da estrutura YAML. |
| BUG-05 | A persistência do cache não verifica explicitamente o sucesso de todas as operações de gravação/movimentação. | Verificar operações e impedir que uma entrada incompleta seja considerada válida. |
| BUG-06 | A retomada confia em `download_pending.yaml` sem validar suficientemente estrutura e chave. | Validar estrutura e consistência da chave antes de retomar; em caso de inválido, interromper com erro claro. |
| BUG-07 | O ponto de entrada resolve YAML em relação ao diretório de trabalho atual. | Resolver a raiz do projeto e caminhos relativos a partir dela, independentemente do CWD. |
| BUG-08 | No ramo de múltiplas áreas, `v` é removido e depois referenciado em `rbind(v$removed, asg$removed)`. | Utilizar a variável de remoções preservada antes de remover `v`, evitando referência a objeto inexistente. |

**BUG-04 não integra o escopo:** a suspeita relativa a `max_records` na chave de cache deixa de ser aplicável porque o método `search` e `max_records` serão removidos. A identidade do cache será revisada em função da mudança de esquema, mas não se implementará correção isolada para esse bug anterior.

## 7. Qualidade, validação e integridade

### 7.1 Validação das entradas

- Validar a estrutura completa dos YAMLs antes de iniciar operações custosas.
- Rejeitar campos obrigatórios ausentes, tipos incorretos, valores fora do domínio e chaves desconhecidas em qualquer nível.
- Não inserir defaults silenciosamente para encobrir configurações incompletas ou inválidas; defaults documentados podem ser aplicados somente quando fizerem parte explícita do contrato da configuração.
- Validar caminhos, existência e legibilidade de arquivos de entrada.
- Validar geometrias, CRS, tipos espaciais e camadas conforme as regras existentes.
- Validar raster, CRS, camada e valores aceitos conforme a implementação atual.
- Validar formato e calendário das datas `eventDate` e `lastInterpreted`.
- Validar cache e arquivos de retomada antes de utilizá-los.

### 7.2 Verificação do processamento

- Verificar contagens antes e depois das etapas de validação, associação espacial e filtros posteriores.
- Verificar contagens por motivo de remoção e por área.
- Verificar consistência das chaves e identificadores usados para deduplicação, associação e linhagem.
- Verificar que as métricas e tabelas mantêm as regras e os resultados de referência.
- Verificar que o Raster filtering não altera entradas de cache.
- Verificar que a retomada utiliza o pedido pendente esperado e que a persistência do cache não deixa entradas parciais válidas.

### 7.3 Validação dos produtos

- Confirmar existência, legibilidade e estrutura dos arquivos gerados.
- Conferir camadas, geometrias, CRS, atributos e contagens de GeoPackage/GeoParquet.
- Conferir cabeçalhos, tipos e conteúdo essencial das tabelas CSV.
- Conferir estrutura do Darwin Core Archive, arquivos internos e proveniência.
- Confirmar que PDFs e figuras são produzidos quando habilitados.
- Confirmar associação dos produtos ao identificador da execução e aos metadados correspondentes.

### 7.4 Testes

Manter o mecanismo de testes existente baseado em `check()`; não introduzir `testthat` sem justificativa específica. Reorganizar os testes existentes para independência dos pontos de entrada e carregamento global.

| ID | Teste | Critério |
|---|---|---|
| VT-01 | Assessment com funções GBIF simuladas | Construção do pedido, importação, validação e produtos intermediários seguem o fluxo de download. |
| VT-02 | Raster filtering com cache sintético válido | Gera perfis e produtos sem depender de Assessment recente. |
| VT-03 | Raster filtering sem acesso GBIF | Nenhuma chamada GBIF ocorre durante o teste. |
| VT-04 | Cache | Leitura, escrita, arquivamento, chave e metadados são consistentes; falhas de persistência não geram entradas válidas. |
| VT-05 | Integridade de entradas | Cache ausente, incompleto, inconsistente ou pendente inválido gera erro claro. |
| VT-06 | Filtros | Predicados GBIF e filtro raster respeitam tipos, valores e contagens esperadas. |
| VT-07 | Métricas | Resultados para dados sintéticos conhecidos correspondem às regras e valores esperados. |
| VT-08 | Produtos espaciais e tabelas | Formatos, CRS, campos, geometrias e contagens são válidos. |
| VT-09 | Relatórios e Darwin Core | Produtos opcionais são gerados com estrutura e proveniência corretas. |
| VT-10 | Configurações YAML | Casos válidos são aceitos; chaves desconhecidas, tipos incorretos e datas inválidas são rejeitados. |
| VT-11 | Execução e caminhos | Mesmo ponto de entrada funciona em IDE e terminal, a partir de diferentes CWDs. |
| VT-12 | Metadados e linhagem | Um único arquivo de metadados por execução contém os campos requeridos e identifica os produtos. |
| VT-13 | Múltiplas áreas | Fluxo completo de combinação, validação e associação não referencia objetos removidos e contabiliza remoções corretamente. |
| VT-14 | Equivalência de refatoração | Para os mesmos dados/configurações, comparar contagens, IDs, métricas, geometrias, atributos, tabelas e proveniência com a versão de referência, considerando apenas correções aprovadas. |

Usar dados sintéticos e mocks para testes determinísticos. Testes com dados reais do GBIF e validação científica independente devem ser identificados separadamente; não presumir que foram executados.

### 7.5 Critérios de aceitação

A refatoração será considerada tecnicamente concluída quando:

1. Os dois fluxos executarem independentemente, sem CLI avançada e sem dependência do CWD.
2. O Assessment utilizar exclusivamente download GBIF e não possuir parâmetros de `search` ou `max_records`.
3. As configurações forem independentes e estritamente validadas.
4. As funcionalidades e produtos definidos neste CIDI forem preservados.
5. Todos os bugs aprovados forem corrigidos e cobertos por testes pertinentes.
6. Os resultados comparáveis forem equivalentes à referência, exceto diferenças explicitamente previstas pelas correções aprovadas.
7. Os metadados, logs e documentação atenderem aos requisitos deste CIDI.
8. Os testes executados e não executados forem explicitamente registrados.

A aceitação técnica não equivale à validação científica dos resultados.

## 8. Configuração e execução

### 8.1 Arquivos de configuração

Manter dois YAMLs completos, independentes e sem herança/composição:

- configuração do Assessment;
- configuração do Raster filtering.

Nomes definidos para os arquivos de configuração: `config/assessment.yaml` e `config/raster_filtering.yaml`. O segundo substitui os nomes anteriores `filter.yaml` e `tocantins_basin_filter.yaml`. Os arquivos de exemplo existentes devem ser revisados e consolidados sem perder configurações úteis.

Cada YAML deve conter todos os parâmetros necessários ao seu fluxo. O YAML do Raster filtering não deve depender do YAML do Assessment.

### 8.2 Pontos de entrada

Manter dois pontos de entrada estáveis, um por fluxo, executáveis tanto pela IDE quanto pelo terminal. Nomes definidos:

- `scripts/run_assessment.R`;
- `scripts/run_raster_filtering.R`.

A configuração deve ser selecionada explicitamente no próprio ponto de entrada ou por mecanismo simples equivalente, sem parser de argumentos, subcomandos ou CLI avançada. O mesmo ponto de entrada deve ser usado na IDE e no terminal.

O utilitário de desenho de áreas permanece disponível como ferramenta auxiliar independente, em `scripts/draw_area.R`.

### 8.3 Estrutura final de diretórios

A organização final do repositório deve seguir esta estrutura, mantendo arquivos de configuração, pontos de entrada, código, documentação, testes, templates e dados separados. Os nomes dos módulos internos podem ser ajustados durante a implementação quando isso melhorar a correspondência com suas responsabilidades, sem criar fragmentação excessiva.

```text
gbif-area-assessment/
├── config/
│   ├── assessment.yaml
│   └── raster_filtering.yaml
├── scripts/
│   ├── run_assessment.R
│   ├── run_raster_filtering.R
│   └── draw_area.R
├── R/
│   ├── config.R
│   ├── area_input.R
│   ├── gbif_query.R
│   ├── gbif_download.R
│   ├── gbif_filters.R
│   ├── gbif_cache.R
│   ├── gbif_processing.R
│   ├── metrics.R
│   ├── raster_filtering.R
│   ├── spatial_outputs.R
│   ├── plots.R
│   ├── darwincore.R
│   └── [logs, relatórios e utilitários compartilhados, conforme necessidade]
├── report/
│   └── [templates e recursos dos relatórios]
├── tests/
│   ├── test_download.R
│   ├── test_raster_filtering.R
│   └── test_outputs.R
├── docs/
│   └── [documentação metodológica e técnica]
├── data/
│   ├── input/
│   └── cache/
├── outputs/
│   └── [execuções e produtos gerados; não versionar resultados de execução por padrão]
├── README.md
├── DESCRIPTION
├── renv.lock
└── .gitignore
```

`R/raster_filtering.R` substitui o módulo anteriormente denominado `R/filtering.R`. O nome deve refletir a responsabilidade do fluxo: aplicar filtros espaciais baseados em raster sobre registros já recuperados e produzir os perfis e produtos correspondentes. O ponto de entrada e o YAML também devem usar o prefixo `raster_filtering`. O fluxo continua independente do Assessment e não consulta o GBIF.

A árvore é a estrutura-alvo do repositório, não uma exigência de que cada item listado em `R/` corresponda obrigatoriamente a um arquivo novo. Reutilizar os módulos existentes quando suas responsabilidades forem coesas; criar ou dividir arquivos somente quando necessário. Diretórios de dados e saída devem respeitar os caminhos configurados nos YAMLs, resolvidos a partir da raiz do projeto.

### 8.4 Caminhos e saídas

- Resolver caminhos relativos a partir da raiz do projeto, nunca a partir do CWD.
- Salvar uma cópia exata da configuração efetiva em cada execução.
- Controlar explicitamente a sobrescrita de arquivos e diretórios de saída.
- Preservar execuções anteriores e dados originais.
- Não duplicar parâmetros em YAML, constantes e argumentos de execução.

## 9. Padrões de engenharia — seção fixa

Esta seção aplica-se a todos os pipelines. Requisitos específicos podem complementá-la, mas não devem contrariá-la sem justificativa explícita.

### 9.1 Reutilização e organização

- O pipeline deve ser reutilizável com diferentes conjuntos de dados e configurações, sem duplicação do código principal.
- Deve possuir um ponto de entrada estável.
- Organizar o código por responsabilidades, com módulos e funções coesos.
- A modularização deve facilitar manutenção, reutilização e verificação, sem fragmentação excessiva.
- Manter o fluxo principal legível e fácil de acompanhar.

### 9.2 Clean Code

- Utilizar nomes claros e consistentes.
- Manter funções com responsabilidades bem definidas e escopo limitado.
- Evitar duplicação, acoplamento desnecessário e efeitos colaterais ocultos.
- Preferir soluções explícitas e simples.
- Criar classes, abstrações e estruturas genéricas somente quando houver benefício concreto.
- Evitar código especulativo, funcionalidades não solicitadas e otimizações prematuras.
- Não ocultar decisões que possam afetar a interpretação científica.

### 9.3 Configuração e execução

- Utilizar configuração externa em YAML, inclusive em pipelines pequenos.
- Validar a configuração antes do processamento.
- Cada configuração deve ser um YAML completo e independente; não implementar herança, inclusão ou composição entre arquivos YAML.
- Resolver caminhos relativos à raiz do projeto, independentemente do diretório a partir do qual o programa for iniciado.
- Salvar uma cópia da configuração efetiva em cada diretório/registro de execução, preservando exatamente os parâmetros utilizados.
- Validar a configuração antes de iniciar o processamento: chaves obrigatórias, tipos, valores permitidos e chaves desconhecidas. A validação não deve alterar silenciosamente os valores fornecidos.
- Permitir execução pela IDE e pelo terminal pelo mesmo ponto de entrada.
- Não implementar CLI avançada nem empacotamento.
- Manter caminhos e parâmetros de execução fora do código, conforme a configuração do projeto.

### 9.4 Documentação

- Incluir README com objetivo, requisitos, preparação do ambiente, configuração, execução, estrutura dos produtos e limitações conhecidas.
- Documentar todas as funções reutilizáveis, sem exigir documentação formal para funções auxiliares triviais e locais.
- Em Python, utilizar docstrings e type hints nas funções reutilizáveis; os tipos devem refletir o comportamento real, sem anotações artificiais.
- Em R, adotar Roxygen2 como padrão para documentar funções reutilizáveis, mesmo quando o projeto não estiver estruturado como pacote.
- Comentar decisões ou trechos não evidentes; evitar comentários que apenas repitam o código.
- Manter a documentação coerente com o comportamento implementado.

### 9.5 Logs e tratamento de erros

- Emitir logs simultaneamente no terminal e em arquivo, mantendo o mesmo registro de eventos.
- Registrar início e término da execução, etapas relevantes, avisos e erros.
- Registrar o tempo de execução de cada etapa, além da duração total do pipeline.
- Mensagens devem permitir identificar a execução, a etapa e o problema.
- Tratar erros em operações externas e limites entre etapas; não mascarar falhas nem continuar silenciosamente quando a integridade estiver comprometida.
- Evitar sistemas redundantes de logs, estado e monitoramento.

### 9.6 Metadados e rastreabilidade

- Gerar um único arquivo de metadados por execução, reunindo as informações de rastreabilidade de todos os produtos daquela execução.
- Registrar, no mínimo, identificador e data/hora da execução, identificação/versão do pipeline, configuração efetiva utilizada, fontes e parâmetros, produtos gerados, status, limitações/ocorrências e versões relevantes do ambiente.
- Registrar o commit/versão Git do código quando disponível. O uso de Git é esperado no fluxo de trabalho, mas a ausência de informação Git não deve impedir a execução.
- Registrar duração total e tempos por etapa, ou referenciar o log que contenha esses tempos.
- Calcular checksums de entradas ou produtos somente quando houver justificativa para verificação de integridade ou identidade; não é requisito universal.
- Associar os metadados à execução de maneira consistente, permitindo identificar os produtos gerados.
- Não duplicar informações em múltiplos mecanismos sem necessidade.
- Preservar os dados originais; não sobrescrever entradas.
- Controlar explicitamente a sobrescrita de produtos e a preservação de execuções anteriores.

### 9.7 Validação e testes

- Validar entradas antes de operações custosas.
- Verificar resultados intermediários e produtos finais conforme os riscos científicos e computacionais.
- Priorizar testes de regras científicas, transformações críticas e integridade dos dados.
- Registrar o que foi efetivamente testado e o que permanece sem validação.
- Não declarar validação científica com base apenas na execução bem-sucedida.

### 9.8 Dependências e ambiente

- Utilizar apenas dependências justificadas pelos requisitos.
- Registrar dependências e versões de forma reproduzível, usando mecanismos usuais da linguagem.
- Documentar requisitos externos relevantes, como GDAL, PROJ, LaTeX ou ferramentas de sistema, quando aplicável.
- Evitar dependências que adicionem camadas sem benefício proporcional.

### 9.9 Simplicidade e verificabilidade

- A solução deve ser compreensível e auditável por uma única pessoa responsável pelo pipeline.
- Não introduzir módulos, camadas, serviços, classes, sistemas de configuração ou infraestrutura sem necessidade demonstrável.
- Não implementar funcionalidades futuras ou hipotéticas.
- Quando uma decisão técnica não estiver especificada e não afetar o resultado científico, adotar a alternativa simples e documentá-la quando relevante.
- Solicitar esclarecimento quando uma decisão puder alterar o resultado científico, a integridade dos dados ou o comportamento exigido.

## 10. Recursos de engenharia condicionais

Avaliar cada recurso conforme a necessidade. Não implementar automaticamente.

| Recurso | Decisão para este projeto | Justificativa/condição |
|---|---|---|
| Cache | Manter | Funcionalidade existente e necessária à reutilização dos downloads; não criar mecanismo paralelo. |
| Retomada | Manter | Funcionalidade existente para downloads GBIF assíncronos; reforçar validação e integridade. |
| Paralelismo | Não adotar nesta refatoração | Não há decisão aprovada nem evidência de necessidade que justifique complexidade adicional. |
| Processamento em blocos | Manter somente onde já faz parte do comportamento atual | Não ampliar nem redesenhar nesta refatoração. |
| Relatório PDF | Manter | Produto funcional existente nos dois fluxos. |
| Benchmarks/profiling | Possibilidade futura, fora do escopo atual | Poderão ser realizados em etapa posterior com dados representativos e medição de tempo/memória. |
| Novas otimizações | Possibilidade futura, fora do escopo atual | Só propor implementação após profiling e verificação de equivalência científica. |

A análise estática identificou pontos que podem merecer investigação futura, mas não foram medidos como gargalos:

- agregação de eventos, especialmente a materialização intermediária de pares evento-espécie e posterior `merge`;
- cálculo de categorias mais frequentes por área, que utiliza estruturas potencialmente densas para combinações de áreas e grupos;
- operações espaciais de interseção/recorte na geração de densidade e coleta de lixo dentro do loop por área;
- comparações par a par de conjuntos de espécies quando houver muitas áreas;
- geração e gravação de camadas espaciais e mapas para volumes elevados.

Esses pontos devem ser tratados somente como hipóteses. Nenhuma alteração de algoritmo para esses itens integra os requisitos de implementação desta versão. As otimizações vetorizadas e baseadas em `data.table` já presentes no código de validação, métricas taxonômicas, densidade e eventos devem ser preservadas.

## 11. Reprodutibilidade e nota metodológica

Cada execução deve permitir reconstruir o contexto do processamento a partir de:

- configuração efetiva;
- fontes e identificadores dos downloads GBIF, incluindo DOI quando disponível;
- filtros e parâmetros utilizados;
- identificação das áreas e geometrias de referência;
- versão do pipeline e commit Git quando disponível;
- versões relevantes de R, pacotes e dependências externas;
- produtos gerados, status, avisos, erros e tempos por etapa.

A nota metodológica deve descrever o processamento efetivamente realizado, distinguindo recuperação, validação técnica, associação espacial, filtragem posterior e métricas. Pode ser incorporada aos metadados ou entregue separadamente em Markdown, conforme a necessidade. Não declarar como realizada uma validação científica que não tenha sido executada.

## 12. Entrega e registro de implementação

A entrega da refatoração deve incluir:

- código-fonte reorganizado;
- dois YAMLs completos e independentes;
- pontos de entrada dos fluxos Assessment e Raster filtering;
- utilitário de desenho de áreas;
- README atualizado, com estrutura de diretórios, configuração, execução, produtos e limitações;
- documentação Roxygen2 de todas as funções reutilizáveis;
- dependências e instruções de ambiente atualizadas;
- testes reorganizados e resultados dos testes executados;
- exemplos de configuração;
- estrutura de produtos, logs, configuração efetiva e metadados conforme este CIDI.

O registro de implementação deve distinguir:

- requisitos implementados;
- requisitos parcialmente ou não implementados;
- bugs corrigidos;
- testes executados e resultados;
- itens não testados, incluindo testes com GBIF real, quando não realizados;
- limitações conhecidas;
- decisões técnicas tomadas durante a implementação.

A responsabilidade pela implementação e pela validação científica permanece com o responsável pelo projeto. O papel deste CIDI é especificar e permitir verificar o trabalho, não afirmar que ele já foi realizado.

## 13. Decisões pendentes e riscos

As decisões sobre nomenclatura dos fluxos, arquivos de configuração, pontos de entrada e estrutura final de diretórios estão fechadas neste documento. A documentação necessária também está especificada; sua produção e atualização são requisitos da implementação, não decisões pendentes.


| ID | Questão/risco | Impacto | Informação necessária | Status |
|---|---|---|---|---|
| DP-02 | Compatibilidade de entradas de cache produzidas pelo esquema anterior. | Técnico/integridade | Implementar e documentar invalidação ou rejeição explícita de caches antigos incompatíveis com o novo esquema. | Deve ser resolvido na implementação; não pode haver equivalência silenciosa. |
| R-01 | Limitações operacionais do GBIF ou rejeição de pedidos grandes/geometrias complexas. | Operacional | Registrar erros e limitações reais observados; não prometer ausência de limites do serviço. | Risco externo. |
| R-02 | Validação do fluxo de download com GBIF real e credenciais do ambiente de execução. | Técnico/científico | Executar teste integrado em ambiente autorizado e registrar resultado. | Não presumir validado. |
| R-03 | Desempenho em conjuntos com milhões de registros. | Técnico | Avaliar futuramente com profiling e dados representativos, caso a execução real indique necessidade. | Fora do escopo atual. |

Não há decisões científicas pendentes para a refatoração além da preservação das regras existentes e da aplicação das regras explícitas deste documento. Qualquer mudança adicional que altere resultados deverá ser submetida ao responsável científico antes da implementação.

## 14. Referências

- Documentação do projeto `gbif-area-assessment`, incluindo os CIDI existentes e o README fornecidos com o código-fonte.
- GBIF. API de ocorrências e downloads: https://www.gbif.org/developer/occurrence
- `rgbif`: documentação do pacote R para acesso ao GBIF: https://docs.ropensci.org/rgbif/
- Darwin Core: https://dwc.tdwg.org/
- GeoParquet: https://geoparquet.org/
