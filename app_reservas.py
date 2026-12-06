#!/usr/bin/env python3
# DATABASE_URL="postgresql://app_reservas:trocar_senha@localhost/reservas" python3 app_reservas.py

import os
from datetime import date, datetime

import psycopg

DSN = os.environ.get("DATABASE_URL", "postgresql://app_reservas@localhost/reservas")
FUSO = "America/Fortaleza"


def ler_int(msg: str) -> int:
    """Lê uma entrada do usuário e a converte para número inteiro."""
    return int(input(msg).strip())


def ler_data(msg: str) -> date:
    """Lê uma data no formato AAAA-MM-DD e retorna um objeto date."""
    return datetime.strptime(input(msg).strip(), "%Y-%m-%d").date()


def ler_datahora(msg: str) -> datetime:
    """Lê data e hora no formato AAAA-MM-DD HH:MM e retorna um objeto datetime."""
    return datetime.strptime(input(msg).strip(), "%Y-%m-%d %H:%M")


def consultar(conn, sql: str, params: tuple = ()):
    """Executa um SQL parametrizado, confirma a transação e retorna (colunas, linhas); em erro do banco, faz rollback, exibe a mensagem e retorna None."""
    try:
        with conn.cursor() as cur:
            cur.execute(sql, params)
            colunas = [c.name for c in cur.description] if cur.description else []
            linhas = cur.fetchall() if cur.description else []
        conn.commit()
        return colunas, linhas
    except psycopg.Error as e:
        conn.rollback()
        print(f"\n[erro do banco] {e.diag.message_primary or e}")
        return None


def mostrar(colunas, linhas) -> None:
    """Calcula a largura de cada coluna e imprime os registros formatados como tabela."""
    if not linhas:
        print("\n(nenhum resultado)")
        return
    texto = [[str(v) if v is not None else "-" for v in l] for l in linhas]
    larguras = [max(len(c), *(len(l[i]) for l in texto)) for i, c in enumerate(colunas)]
    print()
    print(" | ".join(c.ljust(w) for c, w in zip(colunas, larguras)))
    print("-+-".join("-" * w for w in larguras))
    for l in texto:
        print(" | ".join(v.ljust(w) for v, w in zip(l, larguras)))


def listar_agenda(conn) -> None:
    """Solicita o ID da sala e a data, consulta a view v_agenda_dia e exibe as reservas do dia."""
    sala_id = ler_int("ID da sala: ")
    dia = ler_data("Dia (AAAA-MM-DD): ")
    r = consultar(
        conn,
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
    """Coleta os dados da reserva, chama a function criar_reserva no PostgreSQL e exibe o ID criado."""
    usuario_id = ler_int("ID do usuário: ")
    sala_id = ler_int("ID da sala: ")
    inicio = ler_datahora("Início (AAAA-MM-DD HH:MM): ")
    fim = ler_datahora("Fim    (AAAA-MM-DD HH:MM): ")
    participantes = ler_int("Nº de participantes: ")
    finalidade = input("Finalidade: ").strip() or None
    r = consultar(
        conn,
        "SELECT criar_reserva(%s, %s, %s, %s, %s, %s)",
        (usuario_id, sala_id, inicio, fim, participantes, finalidade),
    )
    if r:
        print(f"\nReserva criada com sucesso. ID: {r[1][0][0]}")


def cancelar_reserva(conn) -> None:
    """Solicita o ID da reserva e do usuário e chama a function cancelar_reserva no PostgreSQL."""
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
    """Solicita ano e mês, consulta a materialized view mv_ocupacao_mensal e exibe as salas por taxa de ocupação."""
    ano = ler_int("Ano (ex.: 2026): ")
    mes = ler_int("Mês (1-12): ")
    r = consultar(
        conn,
        """SELECT sala_nome, horas_reservadas, taxa_ocupacao AS ocupacao_percentual
             FROM mv_ocupacao_mensal
            WHERE mes = %s
            ORDER BY taxa_ocupacao DESC""",
        (date(ano, mes, 1),),
    )
    if r:
        mostrar(*r)


MENU = """
=== Reserva de Salas e Laboratórios ===
1) Listar agenda de uma sala
2) Criar reserva
3) Cancelar reserva
4) Relatório de ocupação mensal
0) Sair
"""

ACOES = {
    "1": listar_agenda,
    "2": criar_reserva,
    "3": cancelar_reserva,
    "4": relatorio_ocupacao,
}


def main() -> None:
    """Conecta ao PostgreSQL com o fuso horário configurado e executa o loop do menu principal."""
    try:
        conn = psycopg.connect(DSN, options=f"-c timezone={FUSO}")
    except psycopg.Error as e:
        raise SystemExit(f"Não foi possível conectar ao banco: {e}")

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
                print("\n[entrada inválida] confira o formato (datas: AAAA-MM-DD HH:MM; números inteiros).")
            except (KeyboardInterrupt, EOFError):
                print("\nOperação interrompida.")


if __name__ == "__main__":
    main()
