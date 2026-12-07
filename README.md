# Sistema de Reserva de Salas e Laboratórios

Projeto da disciplina de Banco de Dados implementado sobre **PostgreSQL**, com aplicação CLI em **Python (`psycopg`)** sem uso de ORM.

A aplicação atua apenas como interface de entrada e exibição: todas as regras de negócio, integridade, auditoria, controle de concorrência e segurança ficam centralizadas no banco de dados.

---

## Estrutura do Projeto

| Arquivo | Descrição |
| :--- | :--- |
| [01_schema.sql](01_schema.sql) | Schema completo: extensão `btree_gist`, 4 ENUMs, 6 tabelas, constraints (`EXCLUDE USING gist`), 2 triggers, 3 functions, 2 views, 1 materialized view e role `app_reservas`. |
| [02_popular.sql](02_popular.sql) | Carga inicial de dados: 50 usuários, 20 salas, 5 recursos, vínculos `sala_recurso` e 12.000 reservas no passado via `generate_series`/`random()`. |
| [03_consultas_analiticas.sql](03_consultas_analiticas.sql) | 5 consultas analíticas documentadas (`JOIN`, `GROUP BY`/`HAVING`, subconsulta, `CTE` e window functions). |
| [04_indices_explain.sql](04_indices_explain.sql) | Script de comparação `EXPLAIN (ANALYZE, BUFFERS)` antes e depois da criação de 2 índices B-tree na tabela `reserva`. |
| [05_roteiro_concorrencia_e_analise.md](05_roteiro_concorrencia_e_analise.md) | Resultados reais da análise de índices e roteiro passo a passo de concorrência com 2 sessões simultâneas. |
| [app_reservas.py](app_reservas.py) | Aplicação CLI com 4 funcionalidades (`Listar agenda`, `Criar reserva`, `Cancelar reserva`, `Relatório de ocupação mensal`). |
| [modelagem_der_3fn_reserva_salas.pdf](modelagem_der_3fn_reserva_salas.pdf) | DER conceitual, DER lógico e justificativa formal da 3FN. |
| [projeto 2026.2.pdf](projeto%202026.2.pdf) | Especificação completa do projeto. |

---

## Pré-requisitos

- **PostgreSQL** (com suporte à extensão `btree_gist`)
- **Python 3** com a biblioteca `psycopg` (versão 3):
  ```bash
  pip install "psycopg[binary]"
  ```

---

## Como Configurar e Executar

### 1. Iniciar o PostgreSQL e criar o banco

```bash
sudo systemctl start postgresql
sudo -u postgres createdb reservas
sudo -u postgres psql -d reservas < 01_schema.sql
sudo -u postgres psql -d reservas < 02_popular.sql
```

*(Usa-se `<` para evitar erro de permissão caso o usuário `postgres` do sistema não tenha acesso de leitura à pasta do projeto.)*

### 2. Executar a aplicação CLI

A role `app_reservas` é criada no schema com a senha padrão `trocar_senha`:

```bash
DATABASE_URL="postgresql://app_reservas:trocar_senha@localhost/reservas" python3 app_reservas.py
```

#### Funcionalidades disponíveis no menu
1. **Listar agenda de uma sala** — consulta a view `v_agenda_dia` filtrando por `sala_id` e data.
2. **Criar reserva** — chama a function `criar_reserva(...)` no PostgreSQL.
3. **Cancelar reserva** — chama a function `cancelar_reserva(...)` no PostgreSQL.
4. **Relatório de ocupação mensal** — consulta a materialized view `mv_ocupacao_mensal`.

#### Dados iniciais disponíveis após `02_popular.sql`
- **Usuários (`1` a `50`)**: `1–5` (`PROFESSOR`) e `6–50` (`ALUNO`).
- **Salas (`1` a `20`)**: `1–15` (`SALA`) e `16–20` (`LABORATORIO`), com capacidade `10 + ID * 2` (de **12** na `Sala 1` até **50** na `Sala 20`).
- **Reservas (`1` a `12000`)**: todas no passado (ex.: para testar o relatório mensal na opção `4`, informe o mês anterior ao atual).

---

## Consultas Analíticas, Índices e Concorrência

- **Executar as 5 consultas analíticas**:
  ```bash
  sudo -u postgres psql -d reservas < 03_consultas_analiticas.sql
  ```
- **Executar a análise `EXPLAIN (ANALYZE, BUFFERS)` e criar os 2 índices**:
  ```bash
  sudo -u postgres psql -d reservas < 04_indices_explain.sql
  ```
- **Roteiro de concorrência (2 sessões simultâneas) e análise detalhada**: consulte [05_roteiro_concorrencia_e_analise.md](05_roteiro_concorrencia_e_analise.md).

---

## Regras de Negócio e Segurança no Banco

- **Conflito de horário**: constraint `sem_conflito` (`EXCLUDE USING gist` em `(sala_id WITH =, tstzrange(inicio, fim) WITH &&) WHERE (status = 'ATIVA')`) impede sobreposição mesmo entre transações simultâneas.
- **Regras em trigger (`regras` / `trg_regras_reserva`)**: limita a duração máxima da reserva a **4 horas** e permite no máximo **3 reservas ativas futuras** por usuário.
- **Auditoria (`auditoria` / `trg_auditoria`)**: registra automaticamente em `log_reserva` toda inserção, alteração e cancelamento (`INSERT`, `UPDATE`, `CANCELAMENTO`).
- **Menor privilégio**: a role `app_reservas` possui apenas `SELECT` nas views (`v_agenda_dia`, `v_reservas_usuario`, `mv_ocupacao_mensal`) e `EXECUTE` nas functions (`criar_reserva`, `cancelar_reserva`, `taxa_ocupacao`), sem acesso direto às tabelas.

---

## Resetar o Banco para o Estado Inicial

Para limpar testes e restaurar exatamente a carga inicial antes de uma demonstração (feche antes o app e sessões `psql` abertas):

```bash
sudo -u postgres dropdb --if-exists reservas
sudo -u postgres dropuser --if-exists app_reservas
sudo -u postgres createdb reservas
sudo -u postgres psql -d reservas < 01_schema.sql
sudo -u postgres psql -d reservas < 02_popular.sql
```
