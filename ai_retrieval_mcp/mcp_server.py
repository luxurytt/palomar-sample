"""
STEP 5B: Governed MCP Server for Palomar AI Agents
Connects strictly as ROLE_AGENT_MCP (PII masked via Tag-Based Masking).
Install: pip install mcp snowflake-connector-python
"""
import json
import os
import snowflake.connector
from mcp.server.fastmcp import FastMCP

mcp = FastMCP("palomar-data-foundation")


def _get_conn():
    return snowflake.connector.connect(
        account=os.environ["SNOWFLAKE_ACCOUNT"],
        user=os.environ["SNOWFLAKE_USER"],
        password=os.environ["SNOWFLAKE_PASSWORD"],
        role="ROLE_AGENT_MCP",
        warehouse="WH_BI_AGENT",
        database="PROD_DB",
        schema="CONFORMED",
    )


@mcp.tool()
def get_insured_summary(golden_insured_id: str) -> str:
    """Return governed policy/loss summary for a golden_insured_id (FEIN masked for agents)."""
    with _get_conn() as conn, conn.cursor() as cur:
        cur.execute(
            """
            SELECT i.golden_insured_id, i.insured_name, i.fein,
                   SUM(v.written_premium) AS written_premium,
                   SUM(v.incurred_loss)   AS incurred_loss
            FROM PROD_DB.CONFORMED.DIM_INSURED i
            JOIN PROD_DB.CONFORMED.FCT_POLICY_VALUATION v
              ON i.golden_insured_id = v.golden_insured_id
            WHERE i.golden_insured_id = %s
              AND v.valuation_date = (SELECT MAX(valuation_date) FROM PROD_DB.CONFORMED.FCT_POLICY_VALUATION)
            GROUP BY 1, 2, 3
            """,
            (golden_insured_id,),
        )
        rows = cur.fetchall()
        cols = [d[0] for d in cur.description]
    return json.dumps([dict(zip(cols, r)) for r in rows], default=str)


@mcp.tool()
def search_underwriting_docs(query: str, policy_number: str = "", limit: int = 3) -> str:
    """Hybrid RAG search over chunked submissions, endorsements, and claim notes via Cortex Search."""
    req = {
        "query": query,
        "columns": ["doc_id", "policy_number", "page_number", "doc_type", "chunk_text"],
        "limit": limit,
    }
    if policy_number:
        req["filter"] = {"@eq": {"policy_number": policy_number}}
    payload = json.dumps(req)
    with _get_conn() as conn, conn.cursor() as cur:
        cur.execute(
            "SELECT SNOWFLAKE.CORTEX.SEARCH_PREVIEW('ML_DB.RETRIEVAL.PALOMAR_DOCS_SEARCH', %s)",
            (payload,),
        )
        return cur.fetchone()[0]


if __name__ == "__main__":
    mcp.run()
