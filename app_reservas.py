#!/usr/bin/env python3
"""
Sistema de Reserva de Salas e Laboratórios - aplicação de linha de comando.

IDEIA DO PROJETO
    Esta aplicação é só uma "casca". Ela NÃO valida conflito de horário,
    capacidade nem limite de reservas: quem faz isso é o PostgreSQL.
    O que a aplicação faz:
      1. pergunta os dados ao usuário e confere só o FORMATO (é uma data? é um número?);
      2. chama views e functions do banco com SQL escrito à mão (sem ORM);
      3. mostra o resultado, ou repassa a mensagem de erro (RAISE EXCEPTION) do banco.

O QUE O BANCO PRECISA TER (criado pelos scripts 01_schema.sql e 02_popular.sql)
    v_agenda_dia        view: reservas ativas por sala e dia
    mv_ocupacao_mensal  materialized view: horas e % de ocupação por sala e mês
    criar_reserva(...)  function: valida e insere a reserva, devolve o id
    cancelar_reserva(...) function: cancela uma reserva

COMO RODAR
    pip install "psycopg[binary]"
    export DATABASE_URL="postgresql://app_reservas:SENHA@localhost/reservas"
    python3 app_reservas.py
"""
import os
from datetime import date, datetime

import psycopg  # biblioteca para conversar com o PostgreSQL (psycopg 3)

# Endereço de conexão. Usa a variável de ambiente DATABASE_URL se ela existir;
# senão tenta o padrão abaixo. O usuário é a role app_reservas, que só pode
# executar as functions e ler as views (não acessa as tabelas).
DSN = os.environ.get("DATABASE_URL", "postgresql://app_reservas@localhost/reservas")

# Fuso horário da sessão (João Pessoa). Faz as datas digitadas serem
# interpretadas no horário local e não em UTC.
FUSO = "America/Fortaleza"


# =====================================================================
# LEITURA DA ENTRADA
# Estas funções conferem apenas o FORMATO do que foi digitado. Se estiver
# errado, o Python lança ValueError (tratado no menu principal).
# Nenhuma regra de negócio é checada aqui.
# =====================================================================

def ler_int(msg: str) -> int:
    """Pergunta algo ao usuário e converte a resposta em número inteiro."""
    return int(input(msg).strip())


def ler_data(msg: str) -> date:
    """Pergunta uma data no formato AAAA-MM-DD (ex.: 2026-12-04)."""
    return datetime.strptime(input(msg).strip(), "%Y-%m-%d").date()


def ler_datahora(msg: str) -> datetime:
    """Pergunta data e hora no formato AAAA-MM-DD HH:MM (ex.: 2026-12-04 14:30)."""
    return datetime.strptime(input(msg).strip(), "%Y-%m-%d %H:%M")


# =====================================================================
# ACESSO AO BANCO
# =====================================================================

def consultar(conn, sql: str, params: tuple = ()):
    """
    Executa um comando SQL e devolve (nomes_das_colunas, linhas).

    - Os valores vão em `params` e aparecem no SQL como %s. O psycopg envia
      os dois separados, o que evita SQL injection (nunca monte o SQL
      concatenando texto do usuário).
    - Se der certo: confirma a transação (commit) e devolve o resultado.
    - Se o banco recusar (conflito, capacidade etc.): desfaz (rollback),
      mostra a mensagem escrita no RAISE EXCEPTION do banco e devolve None.
    """
    try:
        with conn.cursor() as cur:
            cur.execute(sql, params)
            # cur.description é None quando o comando não devolve linhas.
            colunas = [c.name for c in cur.description] if cur.description else []
            linhas = cur.fetchall() if cur.description else []
        conn.commit()
        return colunas, linhas
    except psycopg.Error as e:
        conn.rollback()
        # message_primary = só a mensagem do banco, sem detalhes técnicos extras.
        print(f"\n[erro do banco] {e.diag.message_primary or e}")
        return None


def mostrar(colunas, linhas) -> None:
    """Imprime o resultado como uma tabela de texto alinhada."""
    if not linhas:
        print("\n(nenhum resultado)")
        return
    # Converte tudo para texto (None vira "-").
    texto = [[str(v) if v is not None else "-" for v in l] for l in linhas]
    # Largura de cada coluna = o maior entre o título e os valores.
    larguras = [max(len(c), *(len(l[i]) for l in texto)) for i, c in enumerate(colunas)]
    print()
    print(" | ".join(c.ljust(w) for c, w in zip(colunas, larguras)))
    print("-+-".join("-" * w for w in larguras))
    for l in texto:
        print(" | ".join(v.ljust(w) for v, w in zip(l, larguras)))


# =====================================================================
# AS 4 FUNCIONALIDADES
# =====================================================================

def listar_agenda(conn) -> None:
    """
    Funcionalidade 1: lista a agenda de uma sala em um dia.
    Consulta a VIEW v_agenda_dia (que já traz só reservas ativas e os nomes).
    """
    sala_id = ler_int("ID da sala: ")
    dia = ler_data("Dia (AAAA-MM-DD): ")
    r = consultar(
        conn,
        # to_char formata o horário como HH:MM para ficar legível.
        """SELECT to_char(inicio, 'HH24:MI') AS inicio,
                  to_char(fim, 'HH24:MI')    AS fim,
                  usuario_nome, finalidade
             FROM v_agenda_dia
            WHERE sala_id = %s AND dia = %s
            ORDER BY inicio""",
        (sala_id, dia),
    )
    if r:
        mostrar(*r)


def criar_reserva(conn) -> None:
    """
    Funcionalidade 2: cria uma reserva.
    Chama a FUNCTION criar_reserva do banco, que valida tudo (usuário, sala,
    capacidade, horário, conflito, limite de 3 reservas, duração máxima) e
    insere. Se algo falhar, o banco devolve o motivo e a aplicação só mostra.
    """
    usuario_id = ler_int("ID do usuário: ")
    sala_id = ler_int("ID da sala: ")
    inicio = ler_datahora("Início (AAAA-MM-DD HH:MM): ")
    fim = ler_datahora("Fim    (AAAA-MM-DD HH:MM): ")
    participantes = ler_int("Nº de participantes: ")
    # Se o usuário só apertar Enter, a finalidade vira None (NULL no banco).
    finalidade = input("Finalidade: ").strip() or None
    r = consultar(
        conn,
        "SELECT criar_reserva(%s, %s, %s, %s, %s, %s)",
        (usuario_id, sala_id, inicio, fim, participantes, finalidade),
    )
    if r:
        # r = (colunas, linhas); a function devolve o id da nova reserva.
        print(f"\nReserva criada com sucesso. ID: {r[1][0][0]}")


def cancelar_reserva(conn) -> None:
    """
    Funcionalidade 3: cancela uma reserva.
    Chama a FUNCTION cancelar_reserva, que confere se a reserva existe, se
    quem pede é o dono e se ela já não está cancelada.
    """
    reserva_id = ler_int("ID da reserva: ")
    usuario_id = ler_int("ID do usuário (solicitante): ")
    r = consultar(
        conn,
        "SELECT cancelar_reserva(%s, %s)",
        (reserva_id, usuario_id),
    )
    if r:
        print("\nReserva cancelada.")


def relatorio_ocupacao(conn) -> None:
    """
    Funcionalidade 4: relatório de ocupação por sala em um mês.
    Consulta a MATERIALIZED VIEW mv_ocupacao_mensal (resultado já calculado,
    por isso a consulta é rápida). Mostra as salas da mais para a menos ocupada.
    """
    ano = ler_int("Ano (ex.: 2026): ")
    mes = ler_int("Mês (1-12): ")
    r = consultar(
        conn,
        """SELECT sala_nome, horas_reservadas, taxa_ocupacao AS ocupacao_percentual
             FROM mv_ocupacao_mensal
            WHERE mes = %s
            ORDER BY taxa_ocupacao DESC""",
        # A view guarda o mês como o dia 1 (ex.: 2026-12-01).
        (date(ano, mes, 1),),
    )
    if r:
        mostrar(*r)


# =====================================================================
# MENU PRINCIPAL
# =====================================================================

MENU = """
=== Reserva de Salas e Laboratórios ===
1) Listar agenda de uma sala
2) Criar reserva
3) Cancelar reserva
4) Relatório de ocupação mensal
0) Sair
"""

# Liga cada opção do menu à função que a executa.
ACOES = {
    "1": listar_agenda,
    "2": criar_reserva,
    "3": cancelar_reserva,
    "4": relatorio_ocupacao,
}


def main() -> None:
    """Conecta ao banco e repete o menu até o usuário escolher 0 (sair)."""
    try:
        # options define o fuso horário da sessão no PostgreSQL.
        conn = psycopg.connect(DSN, options=f"-c timezone={FUSO}")
    except psycopg.Error as e:
        raise SystemExit(f"Não foi possível conectar ao banco: {e}")

    # "with conn" fecha a conexão corretamente ao sair.
    with conn:
        while True:
            print(MENU)
            opcao = input("Opção: ").strip()
            if opcao == "0":
                break
            acao = ACOES.get(opcao)
            if acao is None:
                print("Opção inválida.")
                continue
            try:
                acao(conn)
            except ValueError:
                # Veio de ler_int / ler_data / ler_datahora: formato errado.
                print("\n[entrada inválida] confira o formato (datas: AAAA-MM-DD HH:MM; números inteiros).")
            except (KeyboardInterrupt, EOFError):
                print("\nOperação interrompida.")


# Só executa main() quando o arquivo é rodado direto (python3 app_reservas.py),
# e não quando é importado por outro arquivo.
if __name__ == "__main__":
    main()
