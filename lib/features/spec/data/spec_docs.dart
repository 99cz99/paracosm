import '../../../core/widgets/doc_viewer.dart';

/// One entry in the 制作规范 list.
class SpecEntry {
  const SpecEntry(this.key, this.title);
  final String key;
  final String title;
}

const specEntries = <SpecEntry>[
  SpecEntry('character', '角色卡制作规范'),
  SpecEntry('world', '世界制作规范'),
  SpecEntry('worldbook', '世界书制作规范'),
  SpecEntry('package', '角色包制作规范'),
];

/// Resolves a doc by key; `manual` serves the 使用手册.
Doc? docForKey(String key) {
  switch (key) {
    case 'character':
      return characterSpec;
    case 'world':
      return worldSpec;
    case 'worldbook':
      return worldbookSpec;
    case 'package':
      return packageSpec;
    case 'manual':
      return manualDoc;
    default:
      return null;
  }
}

const characterSpec = Doc('角色卡制作规范', [
  DocSection('概述', [
    '角色卡（SillyTavern V2/V3）是角色的核心设定，导入后驱动单聊、群聊、剧情里的角色表现。'
        '支持 PNG（含 tEXt 元数据）、JSON 两种格式导入。',
  ]),
  DocSection('核心字段', [
    'name：名字（必填）。',
    'description：角色设定，外貌 / 背景 / 身份，一段话讲清楚「这是谁」。',
    'personality：性格，包括说话方式、语气、习惯。',
    'scenario：场景，开场时角色所处的处境。',
    'first_mes：开场白，角色说给用户的第一句话；alternate_greetings 为备选开场白数组。',
    'mes_example：对话示例，示范角色的说话风格（可多段，聊天时自动注入）。',
    'system_prompt：系统提示，角色行为准则，可较长；skill 角色的核心机制也写在这里。',
    'post_history_instructions：后置指令，放在所有设定/记忆/世界书之后的最高优先级末尾。',
    'creator_notes（备注）、nickname（昵称）为辅助字段。tags（标签）用于角色列表分类检索，可多个。',
  ]),
  DocSection('占位符', [
    '{{char}} 会被替换为角色名，{{user}} 会被替换为用户在「我 → 我的名字」里设置的名字。'
        '人设、开场白、世界书内容与正则脚本宏替换（substituteRegex）中均可使用。',
  ]),
  DocSection('三层解耦', [
    '角色由「core 核心人设 + adaptation 世界适配 + 世界书」三层组成。',
    'core 是跨世界通用的人设；adaptation 是角色在某一个世界里的专属语气/人设；'
        '世界书按关键词注入额外设定。',
  ]),
  DocSection('角色内置世界书', [
    '角色卡可内嵌 character_book / worldbook 字段（角色自带的世界书，不占共享世界书库）：'
        '{"name":...,"description":...,"entries":[{"comment":...,"keys":[...],"content":...}]}。',
    '命中关键词即在单聊、群聊与剧情中自动注入，详情页「参考资料」可查看与测试触发；不会写进共享世界书库。',
  ]),
  DocSection('角色图库与发图', [
    '角色卡可携带图库，导入后聊天里用 <img="图片名"> 引用（图片名对应图库条目名，命中即在消息里显示该图）。',
    '也可写 <img src="https://图片地址"> 引用网络图（需可直连的图床）。',
    '图片来源：V3 assets（icon 作头像，emotion / background 作图库）、'
        'extensions.risuai.additionalAssets（[名字, base64]）、extensions.chub.expressions、'
        'Skill ZIP 里的图片文件（文件名作名字）。',
  ]),
  DocSection('HTML 与正则脚本', [
    '文本字段（first_mes / description 等）可内嵌 HTML：<b>加粗</b>、<i>斜体</i>、'
        '<span style="color:#ff0000">文字色</span>、<div>分块</div>、'
        '<details><summary>折叠标题</summary>展开内容</details>、<style>+class（导入后 CSS 内联）。',
    '复杂替换 / 面板用 data.extensions.regex_scripts 数组：'
        '{"scriptName":"名称","findRegex":"/正则/i","replaceString":"替换（\$1 反向引用）","markdownOnly":true,"placement":[2]}。',
    '生效阶段：markdownOnly:true 仅显示时生效、promptOnly:true 仅发送给 AI 前生效、两者均未设时双端同时生效；'
        '导入后可在「编辑角色」页查看、逐条开关或删除正则脚本。',
  ]),
  DocSection('JSON 示例（骨架，字段值自行填写）', [
    '{\n'
    '  "name": "【自行填写】",\n'
    '  "description": "【自行填写】",\n'
    '  "personality": "【自行填写】",\n'
    '  "scenario": "【自行填写】",\n'
    '  "first_mes": "【自行填写】",\n'
    '  "mes_example": "【自行填写】",\n'
    '  "system_prompt": "【自行填写】",\n'
    '  "post_history_instructions": "【自行填写】"\n'
    '}',
  ]),
  DocSection('导出与导入', [
    '导出为 SillyTavern V2 JSON（不含 app 内部字段，自动同步 extensions.regex_scripts）。',
    '导入：联系人页 → 导入角色，支持 PNG / JSON / Skill（ZIP / Markdown），可批量。',
  ]),
]);

const worldSpec = Doc('世界制作规范', [
  DocSection('概述', [
    '世界（异世界）承载世界规则、初始状态与 NPC 池，可绑定到角色、群聊、剧情。'
        '世界与角色通过「世界适配（adaptation）」解耦。',
  ]),
  DocSection('核心字段', [
    'name：名字（必填）。',
    'description：一段话描述这个世界是什么样。',
    'rulesJson：世界规则（世界观、物理/魔法/社会规则）。',
    'initialStateJson：初始状态（开场时的场景、时间、地点、事件）。',
    'npcPoolJson：NPC 池（世界里可出现的角色/NPC）。',
  ]),
  DocSection('JSON 示例（骨架，字段值自行填写）', [
    '{\n'
    '  "type": "paracosm_world",\n'
    '  "name": "【自行填写】",\n'
    '  "description": "【自行填写】",\n'
    '  "rulesJson": "【自行填写】",\n'
    '  "initialStateJson": "【自行填写】",\n'
    '  "npcPoolJson": "【自行填写】"\n'
    '}',
    '可通过世界详情页「导出 / 导入」，也支持粘贴 JSON 导入。',
  ]),
  DocSection('绑定与注入', [
    '世界可绑定世界书；进入该世界的会话会注入世界规则 + 初始状态 + 绑定的世界书。',
    '群聊与剧情可绑定多个世界（Groups.worldId / Stories.worldId 保留为主世界）。',
  ]),
]);

const worldbookSpec = Doc('世界书制作规范', [
  DocSection('概述', [
    '世界书（lorebook）是一组「关键词 → 内容」条目，当最近消息命中关键词时，'
        '对应条目自动注入 system prompt，无需常驻上下文。',
  ]),
  DocSection('条目字段', [
    'comment / name：条目名称（UI 展示与命中诊断用）。',
    'keys：主触发关键词数组，支持普通子串与 JS 正则（/pattern/flags 或 use_regex:true）。',
    'secondary_keys + selective：次关键词与联合匹配开关（开启 selective 时需主/次同时满足）。',
    'content：条目内容（设定/背景/规则），支持 {{random:a|b}} 随机展开。',
    'constant / enabled：常驻开关（无需关键词始终注入）与启用开关。',
    'priority / position：优先级（降序排列）与注入位置（before_char 置于角色前，默认置于角色与记忆后）。',
    'delay / probability / group：延迟生效消息数、触发概率（0–100）、互斥组（同组仅最高优先级一条生效）。',
    '书级配置：scan_depth（扫描深度）、recursive_scanning / max_recursion_steps（递归触发）、token_budget（Token 预算上限）。',
  ]),
  DocSection('JSON 示例（骨架，字段值自行填写）', [
    '{\n'
    '  "name": "【自行填写】",\n'
    '  "description": "【自行填写】",\n'
    '  "entries": [\n'
    '    {"comment": "【自行填写】", "keys": ["【自行填写】"], "content": "【自行填写】", "priority": 10, "position": "after_char"}\n'
    '  ]\n'
    '}',
    '支持 JSON / Markdown / zip 导入，以及粘贴 JSON 导入。',
  ]),
  DocSection('关键词设计与命中检测', [
    '关键词可用角色名、地点名、专有名词或 /正则/i；英文关键词可在编辑页一键翻译成中文。',
    '世界书编辑页「测试触发」、单聊/群聊 `/lore` 以及 Token 用量面板中的「世界书」区块均可实时查看命中原因、关键词与预算截断情况。',
  ]),
]);

const packageSpec = Doc('角色包制作规范', [
  DocSection('概述', [
    '角色包（Skill）是一个 ZIP 或 Markdown 包，可携带角色人设、成长系统、研究资料与原文。'
        '与单张角色卡相比，角色包更适合带完整机制的复杂角色。',
  ]),
  DocSection('ZIP 结构', [
    '优先找 JSON 角色卡；否则读根目录 SKILL.md 的 frontmatter（name + description，'
        '支持 YAML 块标量 |），正文作为 system_prompt。',
    'references/affinity.json：成长三轴种子（信任 / 堕落度 / H 场景），写入 core["affinity"]。',
    'references/research/*.md + quality-validation.md：研究资料，解析为世界书条目（关键词注入）。',
    'references/sources/**：原文（详情页展示用，不注入）。',
  ]),
  DocSection('JSON 示例（骨架，字段值自行填写）', [
    'references/affinity.json（成长三轴种子）：\n'
    '{\n'
    '  "trust_value": "【自行填写】",\n'
    '  "trust_level": "【自行填写】",\n'
    '  "corruption_value": "【自行填写】",\n'
    '  "corruption_level": "【自行填写】",\n'
    '  "total_h_scenes_completed": "【自行填写】"\n'
    '}',
  ]),
  DocSection('Markdown 结构', [
    '单个 SKILL.md：frontmatter 写 name/description，正文即 system_prompt。',
  ]),
]);

const manualDoc = Doc('软件使用手册', [
  DocSection('简介', [
    'Paracosm 是纯客户端的 AI 角色扮演 App：自带 API key，本地 SQLite 存储，无服务器、无账号、无云同步。',
    '你的角色、剧情、记忆只存本机；API key 仅加密存本机，只用于请求你配置的服务商。',
  ]),
  DocSection('五个主标签', [
    '聊天：单聊与群聊的会话列表，入口处可「新单聊」。',
    '剧情：AI 生成的分支剧情，可回退、存档、重来。',
    '联系人：角色列表、导入、详情与编辑（含头像、标签、置顶）。',
    '异世界：世界与世界书的增删改查、绑定、导入导出。',
    '我：API Provider、采样预设、系统提示词预设、Token 用量统计、向量召回、搜索、助手、制作规范、使用手册、备份恢复、我的名字、检查更新。',
  ]),
  DocSection('导入角色', [
    '联系人 → 导入角色：支持 PNG / JSON 角色卡与 Skill（ZIP / Markdown），可批量多选，也支持粘贴 JSON。',
    '「开始聊天」会自动复用同一「角色 × 世界」下的会话，不会重复新建。',
  ]),
  DocSection('角色创建与编辑', [
    '可在联系人页手动创建角色，也可在聊天页「⋮」菜单 →「编辑人设」修改。',
    '可编辑的字段：角色名、角色设定、性格、场景、开场白、对话示例、系统提示（行为准则）、后置指令、备注、昵称、标签、虚拟/真实年龄，以及可视化管理正则脚本（导入、启用/禁用、删除、清空）。',
    '改完人设后，下一条消息即生效，无需重启。',
  ]),
  DocSection('角色详情页', [
    '点角色进入详情页，可查看/编辑头像、标签、置顶；长文本折叠，内置世界书与原文两级折叠。',
    '世界适配：给角色在某一个世界里绑定专属人设；可绑定 / 编辑 / 解绑。',
    '系统提示词预设：给角色绑定可复用的系统提示词预设（单聊、群聊、剧情均生效）。',
    '全新开始：角色已有该「角色 × 世界」的记忆时，开聊前可选「全新开始」，清空该世界的全部记忆并重建会话。',
    '翻译开场白：把英文开场白逐条翻译成中文缓存。',
    '翻译世界书关键词：把世界书的英文关键词批量翻译成中文（提升命中率）。',
  ]),
  DocSection('年龄字段', [
    '角色可填「虚拟年龄」（对外呈现 / 自称的年龄）与「真实年龄」（设定内实际年龄，仅作幕后「已成年」背书）。',
    '两者都填时，被问及年龄按「虚拟年龄」回答；真实年龄不对外透露。单聊、群聊、剧情与记忆摘要均会同步注入。',
    '自由文本，不随导出、不做内容拦截。',
  ]),
  DocSection('配置 API 与预设', [
    '我 → API Provider：支持 OpenAI 兼容与 Anthropic 两类，内置常用服务商一键模板；可单独配置记忆模型（便宜模型）和 Embedding 模型，支持测试连接与点选切换。API key 只存本地安全存储。',
    '我 → 系统提示词预设：管理可复用的提示词库，支持纯文本与 SillyTavern 预设 JSON 导入（重名可选覆盖并保留角色绑定）与文件导出。',
    '我 → 采样预设：把常用采样参数存成命名预设，聊天页「会话设置」一键套用。',
  ]),
  DocSection('会话设置与 Token 可视化', [
    '聊天页「⋮ → 会话设置」：可为每个会话单独指定 provider、温度、topP、maxTokens、presence/frequency penalty。',
    'Token 详情面板：点击聊天页顶部 Token 栏或「⋮ → Token 用量」打开，可视化展示当前上下文弧形占比、近 16 轮真实消耗折线图、以及当前世界书命中明细（可点开查看每条命中原因与截断情况）。',
    '全局统计：「我 → Token 用量统计」按今日 / 7 天 / 30 天 / 全部查看累计消耗、趋势折线图与各角色/模型排行（包含重生成消耗）。',
    '超过模型上下文窗口上限时，会自动裁剪最早的历史（已进摘要的部分，安全）。',
  ]),
  DocSection('外观颜色', [
    '可自定义用户 / 角色气泡色与文字色：全局在「我」页设置，单会话在聊天页「⋮ → 外观颜色」里覆盖。',
  ]),
  DocSection('单聊', [
    'SSE 流式回复，切后台继续生成；思考型模型（含 <think> 标签、DeepSeek reasoning_content、Claude thinking）自动折叠为可展开的「思考过程」卡片。',
    '多候选回复与重生成：最新 AI 回复下方支持「重生成」和 ← 1/N → 切换候选回复，不满意可随时重抽。',
    '开场白：用户回复前可用 ← / 🎲 / → 切换开场白；长对话提供「回到底部」悬浮按钮。',
    '消息撤回：长按消息 → 选中工具条 →「撤回」。',
  ]),
  DocSection('附件与图片识图', [
    '聊天输入框 📎 可上传图片 / 文件：图片发给模型识图（需视觉模型，如 deepseek-flash、'
        'GLM-4V；纯文本模型读不了图），文本文件读内容发出，其他文件显示为文件卡片。',
  ]),
  DocSection('群聊', [
    '多角色同屏，三种发言模式：auto（AI 决定）/ turn（轮流）/ call（点名 @角色）；可在群信息页直接切换，也可在聊天内用 /mode 切换。',
    '群聊气泡支持 Markdown、选字复制与思考过程折叠；群信息页可增删成员、改群名、换头像、绑定多个世界与世界书、配置采样参数或解散群。',
    '「代入角色记忆」开关：开启后给每个成员注入其在群主世界的单聊记忆；群聊自身的场景状态、摘要与角色对关系也会自动抽取。',
    '自动发言规则：群信息页可配置（正则触发 + 延迟 + 概率），回合结束后自动让指定角色发言。',
  ]),
  DocSection('剧情', [
    'AI 生成分支剧情，自动注入绑定角色人设、世界适配、系统提示词预设、内置与共享世界书；选择时复用已生成分支，未命中才生成。',
    '支持回退、重来、存档（快存 / 重命名 / 删除）、多根节点；分支树可点跳 / 编辑 / 删除节点；正文支持长按选字复制。',
    'choices 为空数组即结局。',
  ]),
  DocSection('世界与世界书', [
    '世界（异世界）承载世界规则、初始状态、NPC 池，可绑定到角色、群聊、剧情；群聊 / 剧情可绑定多个世界。',
    '世界书（lorebook）支持普通子串与 /pattern/flags 正则、次关键词、常驻、延迟触发、概率、互斥组、递归扫描、before_char/after_char 位置与 Token 预算；分角色内置与共享库两类。',
    '世界书编辑页支持「测试触发」命中诊断，英文关键词可一键翻译成中文；世界 / 世界书均支持 JSON / 粘贴导入与导出。',
  ]),
  DocSection('记忆管理、向量召回与斜杠指令', [
    '每轮回复后异步抽取「结构化状态 + 滚动摘要 + 关系 / Skill 成长」，按「角色 × 世界」隔离。',
    '可视化记忆管理：聊天页「⋮ → 记忆管理」可直接查看和修改当前状态（含周围物品/在场人物/关键事实）、滚动摘要（清空摘要自动重置游标）与角色关系/成长数值。',
    '向量召回：「我 → 向量召回」开启后，配合 Provider 的 Embedding 模型自动按相似度检索被裁剪出窗口的早期记忆。',
    '斜杠指令（单聊与群聊均可用）：/status 当前状态 · /relation 关系 · /summary 摘要 · /lore 世界书命中 · /mode 群聊模式 · /help 帮助。',
  ]),
  DocSection('内置助手与制作规范', [
    '我 → 助手：角色 / 世界 / 世界书制作助手 + 软件使用助手；助手消息里含可导入 JSON 时，可一键导入、配图或下载 PNG 角色卡。',
    '直接读取与编辑软件功能：内置助手可自动读取你本地的角色、世界、世界书、预设、记忆与应用设置；涉及修改或删除时会在回复下方生成「操作确认卡片」，经你核对并点击「应用修改 / 确认删除」后才会真正生效（绝不读取或暴露 API Key）。',
    '角色制作助手出的卡可带图：卡里写 <img="名字">（导入时用「配图」按钮传图，按声明顺序映射）'
        '或 <img src="url">（网络图）；「配图」按钮常驻卡片下方，跳过弹窗后仍可随时补图。',
    '我 → 制作规范：角色卡 / 世界 / 世界书 / 角色包四份制作规范。',
  ]),
  DocSection('搜索', [
    '我 → 搜索：可搜角色与消息（消息结果带角色名）。',
  ]),
  DocSection('占位符与用户名', [
    '人设、开场白、世界书内容里可用 {{char}}（角色名）与 {{user}}（你的名字）。',
    '「我 → 我的名字」设置后，{{user}} 会替换成这个名字。',
  ]),
  DocSection('备份与更新', [
    '我 → 备份数据 / 恢复数据：全量 JSON（含媒体附件与脚本变量）导出导入，API key 不随备份导出。',
    '我 → 检查更新：对比 GitHub Releases 提示新版本并跳转下载页。',
  ]),
]);
