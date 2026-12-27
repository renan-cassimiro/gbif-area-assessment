# Registro de implementação — CIDI v1.1 (refatoração)

## Implementado
RF-01 a RF-26 e BUG-01, 02, 03, 05, 06, 07, 08. Versão do pipeline: 0.2.0.

## Testes executados (Linux, R 4.4.3, rgbif 3.9.0, GBIF simulado)
| Suíte | Resultado |
|---|---|
| test_download.R | 31/31 |
| test_outputs.R | 33/33 |
| test_raster_filtering.R | 44/44 |
| test_raster_filtering_events.R | 14/14 |
| test_config_cache.R | 42/42 |

Referência antes da refatoração: 30/31 (asserção de nome de coluna desatualizada), 45/45, 14/14 e falha em test_outputs (BUG-08).

VT-14: versão original (com apenas a linha do BUG-08 corrigida) x refatorada, com os mesmos dados sintéticos, em duas configurações de Assessment (duas áreas, DWCA/sampling event, GeoParquet; uma área, SIMPLE_CSV, GPKG) e respectivos Raster filtering. 120 comparações (CSVs sem chaves/caminhos/MD5, camadas, occurrence.txt, meta.xml, eml.xml normalizado, PNGs); as 2 diferenças são o EML do Raster filtering (ID da run, chave de cache, caminho, versão).

## Não testado
GBIF real e credenciais; desenho interativo; RStudio/Jupyter (só `source()` e `Rscript`); Windows/macOS; volumes grandes; leitura com geopandas; inspeção visual dos PDFs; criação do ambiente a partir do environment.yml além da resolução de dependências. Nenhuma validação científica.

## Decisões técnicas
- Sem defaults: por isso `config_effective.yaml` é a cópia exata do YAML; `config_original.yaml` foi removido.
- `run_status.yaml` e `tables/run_context.rds` substituídos por `run_metadata.yaml` (o contexto do PDF é temporário).
- Cache esquema 2; esquema 1 rejeitado, sem migração.
- `download_pending.yaml` só é apagado depois que o cache é gravado.
- Verificação ponto-no-polígono removida (só era usada por `search`).
- Registro genérico de filtros removido; há uma única função para o filtro raster, com a mesma contabilidade.
- `output.darwin_core` com o texto "null" passa a ser rejeitado.
- `filtering.R` → `raster_filtering.R`; `pipeline.R` → `assessment.R`.
- Desvio do CIDI §8.3: `environment.yml` (Conda) no lugar de `renv.lock`.
- environment.yml: incluídas dependências que faltavam; removidas as não usadas pelo código (stars, raster, sp, readr, jsonlite, vegan, devtools).
- `config/assessment.yaml` baseado no config.yaml (Amazônia); Tocantins como comentário.

- `R/` organizada em subpastas por responsabilidade; `assessment.R` fica na raiz de `R/`. `.gitignore` ancorado na raiz para não ignorar `R/outputs/`.

## Pendências
- Executar um download real pequeno e registrar o resultado (R-02).
- Conferir o `run_label` usado com o raster souza2025 (o YAML antigo usava "tocantins_basin_hess2015").
