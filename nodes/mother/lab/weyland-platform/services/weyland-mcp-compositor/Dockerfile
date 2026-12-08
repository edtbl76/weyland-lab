# weyland-mcp-compositor — FastMCP proxy aggregating the read-only MCP fleet behind one endpoint (B17+B19 Phase 3).
FROM python:3.12.16-slim@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016
# Pinned (2026-10-03): this used to 'pip install fastmcp' unpinned. requirements.txt is frozen from requirements.in.
COPY requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt
RUN useradd -u 10001 -m app
USER 10001
COPY app.py config.py governed_write.py governed_store.py /app/
WORKDIR /app
ENTRYPOINT ["python", "app.py"]
