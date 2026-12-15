"""Small changes to Pipecat so Anthropic's computer toolset works through it.

Pipecat 1.15 describes tools only as function schemas and turns every tool result into a JSON
string. The computer toolset is a provider-side tool (one line in the request) whose results are
images, so three things are patched at import time, each kept as narrow as possible:

1. Provider tools listed under ToolsSchema.custom_tools[AdapterType.ANTHROPIC] are sent as-is.
2. Tool results that are a list of content blocks (an image) are stored and sent as-is instead
   of being JSON-encoded.
3. tool_use and tool_result blocks for toolset members carry toolset_name, which the API expects.

Candidates for upstream: (1) and (2) are general; (3) is Anthropic-specific.
"""

import json

from pipecat.adapters.llm.services import anthropic_adapter
from pipecat.processors.aggregators import llm_response_universal

# ToolsSchema.custom_tools is keyed by adapter; Pipecat's enum has no Anthropic member, so a plain key.
ANTHROPIC_TOOLS = "anthropic"

COMPUTER_MEMBERS = {
    "screenshot", "zoom", "left_click", "right_click", "middle_click", "double_click", "triple_click",
    "left_click_drag", "left_mouse_down", "left_mouse_up", "mouse_move", "type", "key", "hold_key",
    "scroll", "wait", "cursor_position",
}

# tool_call ids that belong to the computer toolset (recorded when the call is dispatched).
computer_ids: set[str] = set()


class _JSONKeepingBlocks:
    """json with a dumps() that leaves a list of content blocks alone."""

    def __getattr__(self, name):
        return getattr(json, name)

    @staticmethod
    def dumps(obj, *args, **kwargs):
        if isinstance(obj, list) and obj and all(isinstance(b, dict) and "type" in b for b in obj):
            return obj
        return json.dumps(obj, *args, **kwargs)


def apply():
    Adapter = anthropic_adapter.AnthropicLLMAdapter

    orig_tools = Adapter.to_provider_tools_format

    def to_provider_tools_format(self, tools_schema):
        out = list(orig_tools(self, tools_schema))
        extra = (tools_schema.custom_tools or {}).get(ANTHROPIC_TOOLS) or []
        return out + list(extra)

    Adapter.to_provider_tools_format = to_provider_tools_format

    orig_msg = Adapter._from_standard_message

    def _from_standard_message(self, message):
        ret = orig_msg(self, message)
        content = ret.get("content") if isinstance(ret, dict) else None
        if isinstance(content, list):
            for block in content:
                if not isinstance(block, dict):
                    continue
                if block.get("type") == "tool_use" and block.get("id") in computer_ids:
                    block["toolset_name"] = "computer"
                elif block.get("type") == "tool_result" and block.get("tool_use_id") in computer_ids:
                    block["toolset_name"] = "computer"
        return ret

    Adapter._from_standard_message = _from_standard_message

    llm_response_universal.json = _JSONKeepingBlocks()


def prune_screenshots(context, keep: int = 2):
    """Screenshots are large: keep only the newest few in the conversation."""
    seen = 0
    for message in reversed(context.get_messages()):
        if not isinstance(message, dict) or message.get("role") != "tool":
            continue
        content = message.get("content")
        if isinstance(content, list) and any(isinstance(b, dict) and b.get("type") == "image" for b in content):
            seen += 1
            if seen > keep:
                message["content"] = "[earlier screenshot removed to save space]"
