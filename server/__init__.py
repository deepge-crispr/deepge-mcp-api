"""What a program that is not a browser gets from DeepGE: the web servers, their jobs, results and citations.

The REST interface (``agent.rest``) and the MCP endpoint (``agent.mcp``) are two ways in to one service (``agent.service``), so a
request means the same thing whichever way it arrives. Everything about what a web server asks of a request is read from the web
server's own config (``agent.schema``), the limits are the website's (``submission``), and sign-in on a deployment that has one is
OAuth (``agent.oauth``) over the site's own login.
"""
