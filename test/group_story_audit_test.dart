import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/features/group_chat/data/group_speaker.dart';
import 'package:paracosm/features/group_chat/presentation/group_chat_controller.dart';
import 'package:paracosm/features/story/data/story_service.dart';

void main() {
  test('GroupSpeaker call mode prefers longer member name on prefix overlap', () {
    final members = [
      (id: 'c1', name: '小爱', joinOrder: 0),
      (id: 'c2', name: '小爱同学', joinOrder: 1),
    ];
    expect(
      GroupSpeaker.determine(
        mode: 'call',
        members: members,
        userText: '请问 @小爱同学 今天天气如何？',
      ),
      'c2',
    );
  });

  test('parseGroupReplies only splits at line start and strips <think> blocks', () {
    final members = [
      (id: 'c1', name: '艾琳'),
      (id: 'c2', name: '莉莉'),
    ];
    const reply = '<think>让艾琳先对莉莉说话：{草稿}</think>\n'
        '艾琳：他转头对莉莉：别走太远。\n'
        '莉莉：好，我就在附近。';
    final segs = GroupChatController.parseGroupReplies(reply, null, members);
    expect(segs, hasLength(2));
    expect(segs[0].speakerId, 'c1');
    expect(segs[0].content, '他转头对莉莉：别走太远。');
    expect(segs[1].speakerId, 'c2');
    expect(segs[1].content, '好，我就在附近。');
  });

  test('StoryService.parseNode strips <think> block containing braces', () {
    const raw = '<think>我打算输出 {"draft": true} 作为参考</think>\n'
        '```json\n'
        '{"narrative":"夜色笼罩钟楼。","choices":["推门进入","绕道观察"]}\n'
        '```';
    final node = StoryService.parseNode(raw);
    expect(node, isNotNull);
    expect(node!.narrative, '夜色笼罩钟楼。');
    expect(node.choices, ['推门进入', '绕道观察']);
  });
}
