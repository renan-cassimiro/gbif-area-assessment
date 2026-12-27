# gbif-area-assessment

Ferramenta descritiva em R para avaliar a disponibilidade e as características de registros de ocorrência do GBIF em áreas de estudo. Não faz inferência ecológica, estimativa de riqueza, correção de viés, rarefação ou modelagem.

Dois fluxos independentes:

| Fluxo | Script | Configuração | GBIF |
|---|---|---|---|
| Assessment | `scripts/run_assessment.R` | `config/assessment.yaml` | baixa via `occ_download` (ou lê o cache) |
| Raster filtering | `scripts/run_raster_filtering.R` | `config/raster_filtering.yaml` | não acessa; cache somente leitura |

## Ambiente (Conda)

```bash
micromamba env create -f environment.yml     # ou mamba/conda
micromamba activate gbif-area-assessment
Rscript -e 'tinytex::install_tinytex()'      # motor LaTeX para o PDF, se não houver
```

Credenciais (só para download), em `~/.Renviron` ou `.Renviron` na raiz: `GBIF_USER`, `GBIF_PWD`, `GBIF_EMAIL`.

## Execução

A configuração é escolhida na variável no topo de cada script. Não há argumentos de linha de comando.

```bash
Rscript scripts/run_assessment.R
Rscript scripts/run_raster_filtering.R
```

Na IDE ou no Jupyter: `source("caminho/para/scripts/run_assessment.R")`. Executar o script linha a linha não funciona, porque a raiz do projeto é obtida da localização do arquivo. Caminhos relativos partem da raiz, não do diretório de trabalho.

Desenhar uma área (sessão interativa): `source("scripts/draw_area.R")` grava `data/input/areas.gpkg`.

## Configuração

YAMLs completos e independentes. **Não há defaults**: toda chave deve estar presente (`null` quando permitido) e chaves desconhecidas são rejeitadas em qualquer nível.

Assessment:

- `input.area`: `mode` (`gpkg` | `draw`), `path`, `layer`, `id_column`, `fix_invalid`.
- `gbif.filters`: mapa dos filtros tipados de `gbif_filter_registry()` (`R/gbif/gbif_filters.R`); `{}` = só o polígono. Intervalos como `{min, max}` ou `"a,b"`. `eventDate` e `lastInterpreted` aceitam apenas `yyyy-mm-dd`.
- `gbif.query`: `format` (`simple_csv` | `dwca`), `dataset_type` (`SAMPLING_EVENT` exige `dwca`), `download_wait_minutes`, `download_poll_seconds`, `keep_download_zip`, `max_retries`, `retry_wait_seconds`.
- `gbif.cache`: `enabled`, `directory`, `use_cached`, `refresh`.
- `analysis`: `density_cell_km`, `top_n`, `low_coverage_pct`, `max_map_points`, `metric_crs`.
- `output`: `directory`, `write_records_layer`, `spatial_format` (`geoparquet` | `gpkg`), `run_label`, `darwin_core`.

Raster filtering:

- `input`: preencher `from_run` (run de assessment concluída) **ou** `cache_entries` (lista de diretórios); a outra fica `null`.
- `filters.spatial.raster`: `enabled`, `path` (EPSG:4326, sem reprojeção), `accepted_values` (códigos numéricos, igualdade exata).
- `analysis`, `output` (sem `write_records_layer`), `logging`.

## Cache e retomada

- Um diretório por chave (hash de geometria, filtros, formato, `dataset_type` e versão do esquema), com `records.rds` e `meta.yaml`. Versões anteriores vão para `archive/`.
- **Esquema 2.** Caches do esquema 1 (versão 0.1.0) são rejeitados pelo Raster filtering e ignorados pelo Assessment, que baixa de novo. `from_run` de runs antigas também é rejeitado. Um `download_pending.yaml` antigo não é retomado.
- Download pendente: rodar de novo retoma o mesmo pedido. Arquivo malformado ou de outra consulta interrompe a execução, sem novo pedido.

## Produtos

`<output.directory>/[<run_label>_]run_YYYYMMDD_HHMMSS/`

| Item | Conteúdo |
|---|---|
| `config_effective.yaml` | cópia exata do YAML usado |
| `run_metadata.yaml` | status, ambiente, Git, fontes (chaves, DOI, áreas em WKT), produtos, limitações, avisos, tempos, linhagem |
| `logs/` | mesmo registro emitido no terminal |
| `tables/` | CSVs |
| `spatial/` | GeoParquet (um por camada) ou um GPKG |
| `figures/`, `report/` | PNGs e PDF |
| `darwincore/` | um ZIP por área (se habilitado) |

Sampling events (`dataset_type: SAMPLING_EVENT`): o download é restrito a registros com `eventID`, e o tipo de dataset é resolvido no registro do GBIF após a importação. Eventos são reconstruídos das ocorrências (`datasetKey` + `eventID`); eventos sem ocorrência na área não aparecem. No Raster filtering são gerados também os perfis de eventos antes e depois.

## Estrutura

```
config/  scripts/  report/  tests/  docs/
R/
  assessment.R          orquestrador do Assessment
  config/               config.R
  input/                area_input.R
  gbif/                 gbif_{query,download,filters,cache,processing}.R, darwincore.R
  analysis/             metrics.R
  raster/               raster_filtering.R (fluxo Raster filtering)
  outputs/              spatial_outputs.R, plots.R
  common/               logging.R, utils.R, report.R, run_metadata.R
data/     entradas e cache (caminhos configuráveis)
outputs/  execuções (não versionado)
```

Os módulos são carregados explicitamente pelos scripts. `roxygen2::roxygenise()` não percorre subpastas de `R/`.

## Testes

```bash
for t in tests/test_*.R; do Rscript "$t"; done
```

GBIF simulado; requer locale UTF-8, pandoc e LaTeX.

## Limitações

- Contagens refletem disponibilidade no GBIF, não esforço amostral nem biodiversidade.
- O download está sujeito aos limites operacionais do GBIF; o pipeline não impõe teto.
- Falhas antes da criação do diretório da run (ex.: YAML inválido) aparecem só no terminal.
- Áreas com geometria idêntica compartilham a chave de cache (e o `area_id` gravado nela).
- Fluxo de download não validado contra a API real nesta versão.
- URIs dos termos específicos do GBIF no DwC-A não foram validados no GBIF Data Validator.
