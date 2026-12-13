import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'store.dart';

const _defaults = [480,660,840,1020,1290];
const _labels = ['Morning plan','First reminder','Second reminder','Third reminder','Daily summary'];

Future<void> _linuxSchedule(bool enabled) async {
  Future<void> systemctl(List<String> args) async {
    final r = await Process.run('systemctl',['--user',...args]);
    if(r.exitCode!=0) throw StateError(r.stderr.toString().trim());
  }
  final config = Platform.environment['XDG_CONFIG_HOME'] ?? '${Platform.environment['HOME']}/.config';
  final units=Directory('$config/systemd/user');
  if(!enabled){
    if(await File('${units.path}/today-reminders.timer').exists()) {
      await systemctl(['disable','--now','today-reminders.timer']);
    }
    return;
  }
  final helper=File('$config/today/reminder.py');
  await helper.parent.create(recursive:true);
  await helper.writeAsString(await rootBundle.loadString('assets/reminder.py'));
  await units.create(recursive:true);
  await File('${units.path}/today-reminders.service').writeAsString('''[Unit]
Description=Check Today task reminders
[Service]
Type=oneshot
ExecStart=/usr/bin/python3 "%E/today/reminder.py"
''');
  await File('${units.path}/today-reminders.timer').writeAsString('''[Unit]
Description=Check Today reminders during the user session
[Timer]
OnCalendar=*-*-* *:*:00
AccuracySec=10s
[Install]
WantedBy=timers.target
''');
  await systemctl(['daemon-reload']);
  await systemctl(['enable','--now','today-reminders.timer']);
}

class ReminderSettings extends StatefulWidget {
  const ReminderSettings(this.store,{super.key});
  final Store store;
  @override State<ReminderSettings> createState()=>_ReminderSettingsState();
}
class _ReminderSettingsState extends State<ReminderSettings> {
  bool enabled=false, ready=false, saving=false;
  List<int> times=List.of(_defaults);
  String error='';
  @override void initState(){super.initState();load();}
  Future<void> load() async {
    final rows=await widget.store.db.query('settings',where:"key IN ('remind.enabled','remind.times')");
    if(!mounted)return;
    for(final r in rows){
      if(r['key']=='remind.times') times=(r['value'] as String).split(',').map(int.parse).toList();
      if(r['key']=='remind.enabled') enabled=r['value']=='1';
    }
    setState(()=>ready=true);
  }
  Future<void> save() async {
    if(saving)return;
    if(enabled && List.generate(4,(i)=>times[i]>=times[i+1]).contains(true)){
      setState(()=>error='Choose five times in order, from morning to evening.');return;
    }
    setState((){saving=true;error='';});
    try{
      if(Platform.isAndroid){
        final allowed=await const MethodChannel('todo/widget').invokeMethod<bool>('scheduleReminders',enabled);
        if(allowed!=true)throw StateError('Allow notifications for Today in Android settings and try again.');
      }else{await _linuxSchedule(enabled);}
      await widget.store.db.transaction((tx) async{
        await tx.rawInsert('INSERT OR REPLACE INTO settings VALUES(?,?)',['remind.enabled',enabled?'1':'0']);
        await tx.rawInsert('INSERT OR REPLACE INTO settings VALUES(?,?)',['remind.times',times.join(',')]);
      });
      if(mounted) Navigator.pop(context);
    }catch(e){if(mounted)setState(()=>error=e.toString());}
    finally{if(mounted)setState(()=>saving=false);}
  }
  TimeOfDay time(int i)=>TimeOfDay(hour:times[i]~/60,minute:times[i]%60);
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('Reminders')),
    body:!ready?const Center(child:CircularProgressIndicator()):ListView(padding:const EdgeInsets.all(16),children:[
      SwitchListTile(title:const Text('Remind me on this device'),value:enabled,onChanged:saving?null:(v)=>setState(()=>enabled=v)),
      for(var i=0;i<times.length;i++)ListTile(title:Text(_labels[i]),trailing:Text(time(i).format(context)),enabled:enabled&&!saving,onTap:()async{
        final selected=await showTimePicker(context:context,initialTime:time(i));
        if(selected!=null && mounted)setState(()=>times[i]=selected.hour*60+selected.minute);
      }),
      if(error.isNotEmpty)Text(error),
      FilledButton(onPressed:saving?null:save,child:const Text('Save reminders'))]));
}
