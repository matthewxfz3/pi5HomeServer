"""pi5trader: an AI-sector paper-trading agent for pi5HomeServer.

TradingAgents (TauricResearch, 0.7.x) rates each stock; this package picks the
stocks, sizes the portfolio inside hard risk limits, places orders on an Alpaca
*paper* account twice per market day, tracks Gemini spend, and publishes a
status document for the Homepage dashboard.
"""

__version__ = "0.1.0"
