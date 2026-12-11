# pi5trader: TradingAgents (pinned) + the pi5 portfolio/scheduling layer. Built on the Pi (arm64).
FROM python:3.13-slim

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_NO_CACHE_DIR=1

# TauricResearch/TradingAgents v0.7.1 (the Python framework; main is now a TypeScript CLI).
ARG TRADINGAGENTS_REF=c4544913a14ed3df5f1ed7b9e8483270ce20682a
RUN pip install "https://github.com/TauricResearch/TradingAgents/archive/${TRADINGAGENTS_REF}.tar.gz" \
      requests tzdata

RUN useradd --uid 1000 --create-home trader
WORKDIR /app
COPY prices.json /app/prices.json
COPY pi5trader /app/pi5trader

USER trader
ENV TRADER_DATA=/data
EXPOSE 9102
HEALTHCHECK --interval=60s --timeout=5s --start-period=60s \
  CMD ["python", "-m", "pi5trader.healthcheck"]
CMD ["python", "-m", "pi5trader", "serve"]
