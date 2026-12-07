# Documentação de Desempenho (Índices) e Concorrência

Este roteiro cobre os dois itens práticos restantes do projeto:
1. **Item 3.4**: 2 índices com comparação `EXPLAIN ANALYZE` antes e depois (análise + espaço para prints).
2. **Item 3.5**: Demonstração de concorrência com duas sessões simultâneas.

---

## Parte 1 — 2 Índices e `EXPLAIN ANALYZE` (Antes x Depois)

### Como executar
Com o banco já criado (`01_schema.sql`) e populado com as 12.000 reservas (`02_popular.sql`), execute:

```bash
psql -d reservas -f 04_indices_explain.sql
```

> Se quiser rodar uma segunda vez do zero, remova os índices antes com:
> `DROP INDEX IF EXISTS idx_reserva_usuario_status_inicio, idx_reserva_inicio_ativa;`

### Os 2 índices criados
1. **`idx_reserva_usuario_status_inicio`** em `reserva (usuario_id, status, inicio)`
   - **Por que foi criado**: a tabela `reserva` não possui índice automático em `usuario_id` (chaves estrangeiras não criam índice sozinhas no PostgreSQL). Esse índice acelera consultas por histórico/reservas do usuário e também a contagem de reservas futuras ativas feita pelo trigger `trg_regras_reserva`.
2. **`idx_reserva_inicio_ativa`** em `reserva (inicio) WHERE status = 'ATIVA'`
   - **Por que foi criado**: é um índice **parcial** (indexa apenas reservas ativas, ocupando menos espaço). Ele acelera consultas analíticas e relatórios que filtram reservas ativas dentro de um intervalo de datas (`inicio`).

### O que observar nos prints (Antes x Depois)
- **Antes dos índices**:
  - Ambas as consultas tendem a usar **`Seq Scan on reserva`** (leitura sequencial da tabela inteira), lendo e descartando milhares de linhas (`Rows Removed by Filter`).
- **Depois dos índices**:
  - **Consulta A** passa a usar **`Bitmap Index Scan` / `Index Scan`** em `idx_reserva_usuario_status_inicio`, acessando apenas as ~215 reservas ativas do usuário 10 sem descartar o restante da tabela.
  - **Consulta B** passa a usar **`Index Scan`** em `idx_reserva_inicio_ativa`, lendo apenas os ~30 dias solicitados dentre os 600 dias populados (~5% da tabela).
  - Observe a queda em **blocos lidos (`Buffers: shared hit=...`)** e em **`Execution Time`**.

### Resultados reais obtidos na execução (`04_indices_explain.sql`)

| Consulta | Plano ANTES | Execution Time ANTES | Plano DEPOIS | Execution Time DEPOIS |
| :--- | :--- | :--- | :--- | :--- |
| **Consulta A** (`usuario_id = 10`, `ATIVA`) | `Seq Scan on reserva` (`11.788` linhas descartadas, `137` blocos) | `0.978 ms` | `Bitmap Index Scan` em `idx_reserva_usuario_status_inicio` + `Bitmap Heap Scan` (`106` blocos) | `0.141 ms` (~6,9x mais rápido) |
| **Consulta B** (janela de 30 dias `ATIVA`) | `Seq Scan on reserva` (`11.514` linhas descartadas, `137` blocos) | `1.406 ms` | `Index Scan` em `idx_reserva_inicio_ativa` (`50` blocos) | `0.133 ms` (~10,6x mais rápido) |

<details>
<summary>Saída completa capturada do terminal</summary>

```text
-- ANTES (Consulta A)
 Sort  (cost=325.25..325.78 rows=213 width=28) (actual time=0.778..0.783 rows=213 loops=1)
   Sort Key: inicio DESC
   Sort Method: quicksort  Memory: 41kB
   Buffers: shared hit=32 read=105
   ->  Seq Scan on reserva  (cost=0.00..317.01 rows=213 width=28) (actual time=0.022..0.752 rows=213 loops=1)
         Filter: ((usuario_id = 10) AND (status = 'ATIVA'::status_reserva))
         Rows Removed by Filter: 11788
         Buffers: shared hit=32 read=105
 Planning Time: 0.773 ms
 Execution Time: 0.978 ms

-- ANTES (Consulta B)
 Sort  (cost=440.04..440.09 rows=20 width=12) (actual time=1.390..1.391 rows=20 loops=1)
   Sort Key: (count(*)) DESC
   Sort Method: quicksort  Memory: 25kB
   Buffers: shared hit=140
   ->  HashAggregate  (cost=439.41..439.61 rows=20 width=12) (actual time=1.380..1.382 rows=20 loops=1)
         Group Key: sala_id
         Batches: 1  Memory Usage: 24kB
         Buffers: shared hit=137
         ->  Seq Scan on reserva  (cost=0.00..437.03 rows=477 width=4) (actual time=0.003..1.181 rows=487 loops=1)
               Filter: ((status = 'ATIVA'::status_reserva) AND (inicio < CURRENT_DATE) AND (inicio >= (CURRENT_DATE - '30 days'::interval)))
               Rows Removed by Filter: 11514
               Buffers: shared hit=137
 Planning Time: 0.273 ms
 Execution Time: 1.406 ms

-- DEPOIS (Consulta A)
 Sort  (cost=160.98..161.51 rows=213 width=28) (actual time=0.123..0.127 rows=213 loops=1)
   Sort Key: inicio DESC
   Sort Method: quicksort  Memory: 41kB
   Buffers: shared hit=104 read=2
   ->  Bitmap Heap Scan on reserva  (cost=6.47..152.74 rows=213 width=28) (actual time=0.029..0.101 rows=213 loops=1)
         Recheck Cond: ((usuario_id = 10) AND (status = 'ATIVA'::status_reserva))
         Heap Blocks: exact=104
         Buffers: shared hit=104 read=2
         ->  Bitmap Index Scan on idx_reserva_usuario_status_inicio  (cost=0.00..6.42 rows=213 width=0) (actual time=0.016..0.016 rows=213 loops=1)
               Index Cond: ((usuario_id = 10) AND (status = 'ATIVA'::status_reserva))
               Buffers: shared read=2
 Planning Time: 0.106 ms
 Execution Time: 0.141 ms

-- DEPOIS (Consulta B)
 Sort  (cost=30.39..30.44 rows=20 width=12) (actual time=0.122..0.122 rows=20 loops=1)
   Sort Key: (count(*)) DESC
   Sort Method: quicksort  Memory: 25kB
   Buffers: shared hit=47 read=3
   ->  HashAggregate  (cost=29.76..29.96 rows=20 width=12) (actual time=0.117..0.119 rows=20 loops=1)
         Group Key: sala_id
         Batches: 1  Memory Usage: 24kB
         Buffers: shared hit=47 read=3
         ->  Index Scan using idx_reserva_inicio_ativa on reserva  (cost=0.29..27.37 rows=477 width=4) (actual time=0.029..0.076 rows=487 loops=1)
               Index Cond: ((inicio >= (CURRENT_DATE - '30 days'::interval)) AND (inicio < CURRENT_DATE))
               Buffers: shared hit=47 read=3
 Planning Time: 0.059 ms
 Execution Time: 0.133 ms
```

</details>

---

## Parte 2 — Demonstração de Concorrência (Duas Sessões Simultâneas)

### Objetivo
Provar que dois usuários conectando ao mesmo tempo não conseguem reservar a mesma sala em horários sobrepostos, mesmo que ambos iniciem a operação antes de qualquer um concluir — graças à constraint `sem_conflito` (`EXCLUDE USING gist`) aliada ao controle transacional do PostgreSQL.

### Roteiro passo a passo (2 terminais)

Abra **dois terminais** conectados ao banco `reservas` (pode usar `psql -d reservas` ou `psql -U app_reservas -d reservas`):

| Passo | Terminal 1 (Sessão A — Usuário 1) | Terminal 2 (Sessão B — Usuário 2) | O que acontece no PostgreSQL |
| :---: | :--- | :--- | :--- |
| **1** | `SET timezone = 'America/Fortaleza';`<br>`BEGIN;` | `SET timezone = 'America/Fortaleza';`<br>`BEGIN;` | As duas sessões iniciam transações independentes com o mesmo fuso horário. |
| **2** | `SELECT criar_reserva(1, 1, '2026-12-10 14:00', '2026-12-10 16:00', 10, 'Aula Sessao 1');` | *(aguarde o passo 2 do Terminal 1 retornar o ID)* | A Sessão A valida as regras, insere a reserva na sala `1` (`14:00–16:00`) e obtém o lock no índice GiST da constraint `sem_conflito`. Como não houve `COMMIT` ainda, a reserva está pendente. |
| **3** | *(mantenha a transação aberta, sem `COMMIT` ainda)* | `SELECT criar_reserva(2, 1, '2026-12-10 15:00', '2026-12-10 17:00', 8, 'Reuniao Sessao 2');` | **A Sessão B fica travada (em espera)!** O PostgreSQL detecta conflito potencial no `EXCLUDE USING gist` com a linha não confirmada da Sessão A e aguarda o desfecho da transação A. |
| **4** | `COMMIT;` | *(observe o Terminal 2 imediatamente após o `COMMIT`)* | A Sessão A confirma sua reserva. No mesmo instante, o Terminal 2 é desbloqueado e recebe:<br>`ERROR:  A sala já está reservada neste horário` (capturado do `exclusion_violation` pela function `criar_reserva`). |
| **5** | — | `ROLLBACK;` | A Sessão B encerra a transação abortada. Apenas a reserva da Sessão A foi gravada. |

### Observação importante para a apresentação oral
- **E se a Sessão A desse `ROLLBACK` no passo 4 em vez de `COMMIT`?**
  - Como a Sessão B estava apenas aguardando a confirmação da Sessão A, assim que a Sessão A executasse `ROLLBACK;`, a Sessão B seria desbloqueada e **conseguiria gravar a reserva normalmente**.
- **Por que isso importa?**
  - Mostra que a validação não sofre de *race condition* (como aconteceria se a checagem fosse feita em código Python com `SELECT` antes do `INSERT`). A garantia é atômica dentro do SGBD.

### Registro do resultado executado
*(Cole aqui a saída/print dos dois terminais ao executar o roteiro acima.)*
