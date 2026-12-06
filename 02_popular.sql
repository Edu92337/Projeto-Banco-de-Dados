SET timezone = 'America/Fortaleza';

-- Insere 50 usuários usando generate_series(1, 50), definindo os 5 primeiros como PROFESSOR e os demais como ALUNO.
INSERT INTO usuario (nome, email, perfil)
SELECT 'Usuario ' || g,
       'usuario' || g || '@ufpb.br',
       (CASE WHEN g <= 5 THEN 'PROFESSOR' ELSE 'ALUNO' END)::perfil_usuario
  FROM generate_series(1, 50) AS g;

-- Insere 20 salas com capacidade de 12 a 50 lugares distribuídas em 4 blocos (15 SALA e 5 LABORATORIO).
INSERT INTO sala (nome, tipo, capacidade, bloco)
SELECT 'Sala ' || g,
       (CASE WHEN g <= 15 THEN 'SALA' ELSE 'LABORATORIO' END)::tipo_sala,
       10 + g * 2,
       'Bloco ' || ((g % 4) + 1)
  FROM generate_series(1, 20) AS g;

-- Cadastra os 5 recursos disponíveis para associação às salas.
INSERT INTO recurso (nome) VALUES
    ('Projetor'), ('Computadores'), ('Quadro branco'), ('Ar-condicionado'), ('Ponto de rede');

-- Associa 1 Projetor e 1 Quadro branco a todas as salas combinando sala e recurso via CROSS JOIN.
INSERT INTO sala_recurso (sala_id, recurso_id, quantidade)
SELECT s.id, r.id, 1
  FROM sala s
 CROSS JOIN recurso r
 WHERE r.nome IN ('Projetor', 'Quadro branco');

-- Associa 20 Computadores apenas às salas do tipo LABORATORIO.
INSERT INTO sala_recurso (sala_id, recurso_id, quantidade)
SELECT s.id, r.id, 20
  FROM sala s
 CROSS JOIN recurso r
 WHERE s.tipo = 'LABORATORIO' AND r.nome = 'Computadores';

-- Gera 12.000 reservas no passado (20 salas x 600 dias, 1 por sala/dia para evitar conflito e limite futuro),
-- sorteando usuário (1–50), início (8h–17h), duração (1h–2h), participantes (1–10) e ~10% como CANCELADA.
INSERT INTO reserva (usuario_id, sala_id, inicio, fim, num_participantes, status, finalidade)
SELECT 1 + floor(random() * 50)::int,
       t.sala_id,
       t.inicio,
       t.inicio + t.duracao * interval '1 hour',
       1 + floor(random() * 10)::int,
       (CASE WHEN random() < 0.1 THEN 'CANCELADA' ELSE 'ATIVA' END)::status_reserva,
       'Aula ou estudo'
  FROM (
        SELECT s.id AS sala_id,
               CURRENT_DATE - d.dia + (8 + floor(random() * 10)::int) * interval '1 hour' AS inicio,
               1 + floor(random() * 2)::int AS duracao
          FROM sala s
         CROSS JOIN generate_series(1, 600) AS d(dia)
       ) t;

-- Recalcula e preenche a materialized view mv_ocupacao_mensal com os dados recém-inseridos.
REFRESH MATERIALIZED VIEW mv_ocupacao_mensal;
