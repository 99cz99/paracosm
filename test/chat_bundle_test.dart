import 'dart:io';
import 'dart:convert';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paracosm/core/db/database.dart';
import 'package:paracosm/features/chat/data/chat_bundle.dart';

void main() {
 test('bundle restores attachment bytes after source files disappear', () async {
  final root=await Directory.systemTemp.createTemp('mj-bundle-');
  addTearDown(()=>root.delete(recursive:true));
  final db=AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  await db.insertCharacter(CharactersCompanion.insert(id:'c',name:'c',corePersonaJson:'{}',sourceType:'manual',createdAt:1,updatedAt:1));
  await db.insertSession(SessionsCompanion.insert(id:'s',characterId:'c',createdAt:1,updatedAt:1,lastMessageAt:1));
  for(final type in ['image','file']){
   final file=await File('${root.path}/$type.bin').writeAsBytes([1,2,3]);
   await db.insertMessage(MessagesCompanion.insert(id:type,sessionId:'s',role:'user',content:file.path,orderIndex:type=='image'?0:1,timestamp:1,type:Value(type)));
  }
  final service=ChatBundle(db,root);
  final saved=await service.export('s');
  for(final file in await root.list().toList()){await file.delete();}
  final imported=await service.import('s',saved);
  final rows=await db.getMessages(imported);
  expect(jsonDecode(rows.first.metadata)['filename'], 'image.bin');
  expect(jsonDecode(rows.last.metadata)['filename'], 'file.bin');
  expect(rows.map((row)=>row.type),['image','file']);
  for(final row in rows){expect(await File(row.content).readAsBytes(),[1,2,3]);}
  final invalid=jsonDecode(saved);
  invalid['messages'][0].remove('media');
  await expectLater(service.import('s',jsonEncode(invalid)),throwsException);
  expect(await db.select(db.sessions).get(),hasLength(2));
  await File(rows.first.content).delete();
  await expectLater(service.export(imported),throwsException);
 });
}
