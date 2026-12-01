import os

import psycopg
from flask import Flask, abort, jsonify, request
from psycopg import sql

app = Flask(__name__)


@app.before_request
def verifier_cle():
    if request.headers.get("Authorization") != f"Bearer {os.environ['API_KEY']}":
        abort(401)


@app.get("/data/<table>")
def lire(table):
    with psycopg.connect(os.environ["DB_DSN"]) as conn:
        tables = [r[0] for r in conn.execute(
            "SELECT table_name FROM information_schema.tables WHERE table_schema = 'public'")]
        if table not in tables:  # nom vérifié : pas d'injection SQL
            abort(404)
        rows = conn.execute(sql.SQL("SELECT row_to_json(t) FROM {} t").format(sql.Identifier(table)))
        return jsonify([r[0] for r in rows])
