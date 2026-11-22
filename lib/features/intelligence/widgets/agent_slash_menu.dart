import 'package:flutter/material.dart';

import '../../../services/intelligence/agent_slash_command.dart';
import '../../../widgets/filmly_design.dart';

/// 根据斜杠命令类型判断点击菜单项后是否应直接发送。
bool shouldSendSlashImmediately(AgentSlashCommandType type) {
  return switch (type) {
    AgentSlashCommandType.audit ||
    AgentSlashCommandType.rename ||
    AgentSlashCommandType.memory ||
    AgentSlashCommandType.clear => true,
    AgentSlashCommandType.find || AgentSlashCommandType.recommend => false,
  };
}

/// 轻量斜杠命令提示浮层（参考 opencode / pi agent 的克制纯文字排版）。
class AgentSlashMenu extends StatelessWidget {
  const AgentSlashMenu({
    super.key,
    required this.commands,
    required this.onSelect,
  });

  final List<AgentSlashCommandSpec> commands;
  final ValueChanged<AgentSlashCommandSpec> onSelect;

  @override
  Widget build(BuildContext context) {
    if (commands.isEmpty) return const SizedBox.shrink();
    return Container(
      key: const Key('agent_slash_menu'),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: FilmlyPalette.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: FilmlyPalette.divider),
        boxShadow: FilmlyPalette.cardShadow,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < commands.length; i++) ...[
              if (i > 0)
                const Divider(
                  height: 1,
                  thickness: 1,
                  indent: 14,
                  endIndent: 14,
                  color: FilmlyPalette.divider,
                ),
              _SlashCommandRow(
                spec: commands[i],
                onTap: () => onSelect(commands[i]),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SlashCommandRow extends StatelessWidget {
  const _SlashCommandRow({required this.spec, required this.onTap});

  final AgentSlashCommandSpec spec;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key('agent_slash_item_${spec.type.name}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Text(
                spec.command,
                style: const TextStyle(
                  color: FilmlyPalette.accent,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'Menlo',
                ),
              ),
              const SizedBox(width: 8),
              Text(
                spec.title,
                style: const TextStyle(
                  color: FilmlyPalette.textPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  spec.description,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    color: FilmlyPalette.textMuted,
                    fontSize: 11.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
