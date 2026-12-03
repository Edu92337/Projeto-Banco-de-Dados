-- =====================================================================
-- Carga de dados para testes e demonstração
-- =====================================================================
-- O projeto pede o banco populado com salas, alunos e recursos, e pelo
-- menos 10 mil reservas geradas com generate_series/random().
--
-- Rode DEPOIS do 01_schema.sql:
--     psql -d reservas -f 02_popular.sql
-- =====================================================================

SET timezone = 'America/Fortaleza';

-- ---------------------------------------------------------------------
-- 50 usuários.
-- generate_series(1, 50) gera os números 1, 2, ..., 50 (um por linha).
-- O CASE faz os 5 primeiros serem PROFESSOR e o resto ALUNO.
-- ::perfil_usuario converte o texto para o tipo ENUM.
-- ---------------------------------------------------------------------
INSERT INTO usuario (nome, email, perfil)
SELECT 'Usuario ' || g,                  -- || concatena textos: 'Usuario 1', 'Usuario 2'...
       'usuario' || g || '@ufpb.br',
       (CASE WHEN g <= 5 THEN 'PROFESSOR' ELSE 'ALUNO' END)::perfil_usuario
  FROM generate_series(1, 50) AS g;

-- ---------------------------------------------------------------------
-- 20 salas: as 15 primeiras são salas comuns e as 5 últimas, laboratórios.
-- Capacidade = 10 + 2*g (de 12 a 50). Blocos de 1 a 4 (g % 4 = resto da divisão).
-- ---------------------------------------------------------------------
INSERT INTO sala (nome, tipo, capacidade, bloco)
SELECT 'Sala ' || g,
       (CASE WHEN g <= 15 THEN 'SALA' ELSE 'LABORATORIO' END)::tipo_sala,
       10 + g * 2,
       'Bloco ' || ((g % 4) + 1)
  FROM generate_series(1, 20) AS g;

-- ---------------------------------------------------------------------
-- Recursos (equipamentos) disponíveis.
-- ---------------------------------------------------------------------
INSERT INTO recurso (nome) VALUES
    ('Projetor'), ('Computadores'), ('Quadro branco'), ('Ar-condicionado'), ('Ponto de rede');

-- ---------------------------------------------------------------------
-- Liga recursos às salas (tabela N:N sala_recurso).
-- 1) Toda sala tem 1 projetor e 1 quadro branco.
--    CROSS JOIN combina TODA sala com TODO recurso; o WHERE filtra só os dois.
-- ---------------------------------------------------------------------
INSERT INTO sala_recurso (sala_id, recurso_id, quantidade)
SELECT s.id, r.id, 1
  FROM sala s
 CROSS JOIN recurso r
 WHERE r.nome IN ('Projetor', 'Quadro branco');

-- 2) Só os laboratórios têm computadores (20 em cada).
INSERT INTO sala_recurso (sala_id, recurso_id, quantidade)
SELECT s.id, r.id, 20
  FROM sala s
 CROSS JOIN recurso r
 WHERE s.tipo = 'LABORATORIO' AND r.nome = 'Computadores';

-- ---------------------------------------------------------------------
-- 12.000 reservas (20 salas x 600 dias), todas NO PASSADO.
--   * Uma reserva por sala por dia -> nunca há conflito de horário.
--   * Passado -> não esbarra na regra "máximo 3 reservas futuras".
--   * Hora de início aleatória entre 8h e 17h; duração de 1 ou 2 horas.
--   * ~10% saem canceladas (random() < 0.1), o resto ativas.
-- A subconsulta (t) gera, para cada sala e cada dia, o início e a duração.
-- random() devolve um número entre 0 e 1; floor() arredonda para baixo.
-- ---------------------------------------------------------------------
INSERT INTO reserva (usuario_id, sala_id, inicio, fim, num_participantes, status, finalidade)
SELECT 1 + floor(random() * 50)::int,                     -- usuário sorteado de 1 a 50
       t.sala_id,
       t.inicio,
       t.inicio + t.duracao * interval '1 hour',          -- fim = início + duração
       1 + floor(random() * 10)::int,                     -- 1 a 10 participantes (cabe em qualquer sala)
       (CASE WHEN random() < 0.1 THEN 'CANCELADA' ELSE 'ATIVA' END)::status_reserva,
       'Aula ou estudo'
  FROM (
        SELECT s.id AS sala_id,
               -- (hoje - d.dia dias) + hora sorteada entre 8 e 17
               CURRENT_DATE - d.dia + (8 + floor(random() * 10)::int) * interval '1 hour' AS inicio,
               1 + floor(random() * 2)::int AS duracao    -- 1 ou 2 horas
          FROM sala s
         CROSS JOIN generate_series(1, 600) AS d(dia)     -- 600 dias para trás
       ) t;

-- Preenche a materialized view com os dados recém-carregados.
-- (Ela guarda o resultado e não se atualiza sozinha.)
REFRESH MATERIALIZED VIEW mv_ocupacao_mensal;
