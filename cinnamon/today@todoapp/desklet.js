const Desklet = imports.ui.desklet;
const St = imports.gi.St;
const Gio = imports.gi.Gio;
const GLib = imports.gi.GLib;
const Mainloop = imports.mainloop;
const Tweener = imports.ui.tweener;
const Main = imports.ui.main;
const Clutter = imports.gi.Clutter;
const Settings = imports.ui.settings;

class TodayDesklet extends Desklet.Desklet {
  constructor(meta,id) {
    super(meta,id);
    this.script=meta.path+'/store.py';
    this.app=GLib.build_filenamev([GLib.get_user_data_dir(),'todo_app','bundle','todo_app']);
    this.launch(true);
    this.box=new St.BoxLayout({vertical:true});
    this.setContent(this.box);
    this.settings=new Settings.DeskletSettings(this,meta.uuid,id);
    this.settings.bind('opacity','opacity',()=>this.style());
    this.settings.bind('sound','sound');
    this.content.set_style('background-color:transparent;border:0;padding:0;');
    this.style();
    this.header=new St.Label({text:'Today',style:'font-size:24px;font-weight:bold'});
    this.rows=new St.BoxLayout({vertical:true});
    this.entry=new St.Entry({hint_text:'Add a task and press Enter',can_focus:true});
    const addTask=()=>{
      const title=this.entry.get_text().trim();
      if(title && title.length<=240 && this.owner && !this.mutating)this.run(['add',this.owner,title]);
    };
    this.entry.set_hint_text('New task for today');
    this.entry.set_style('padding:8px;border-radius:11px;background-color:rgba(20,24,20,0.48);color:white;');
    this.entry.clutter_text.set_max_length(240);
    this.entry.clutter_text.connect('activate',addTask);
    this.composer=new St.BoxLayout({style:'spacing:8px;'});
    this.entry.x_expand=true;
    const plus=new St.Button({label:'+',accessible_name:'Add task',can_focus:true,
      style:'font-size:20px;font-weight:bold;color:#171b15;background-color:#d9ed90;border-radius:12px;padding:2px 12px;'});
    plus.connect('clicked',addTask);
    this.composer.add_child(this.entry);
    this.composer.add_child(plus);
    const open=this.openList=new St.Button({label:'Open task list ↗',can_focus:true,
      style:'font-size:11px;color:#d9ed90;background-color:rgba(20,24,20,0.45);padding:6px;border-radius:9px;'});
    open.connect('clicked',()=>this.launch(false));
    [this.header,this.composer,this.rows,open].forEach(w=>this.box.add_child(w));
    this.run(['list']);
    this.timer=Mainloop.timeout_add_seconds(5,()=>{this.run(['list']);return true;});
  }
  launch(background){
    if(GLib.file_test(this.app,GLib.FileTest.IS_EXECUTABLE)){
      Gio.Subprocess.new(background?[this.app,'--desklet']:[this.app],Gio.SubprocessFlags.NONE);
    }
  }
  style(){this.box.set_style('width:310px;padding:16px;spacing:10px;border:1px solid rgba(255,255,255,0.18);border-radius:22px;color:white;background-color:rgba(25,30,25,'+(this.opacity/100)+');');}
  run(args){
    if(this.mutating || (this.busy && args[0]==='list'))return;
    this.mutating=args[0]!=='list';
    const ticket=this.ticket=(this.ticket||0)+1;
    this.busy=true;
    const proc=Gio.Subprocess.new(['python3',this.script,...args],Gio.SubprocessFlags.STDOUT_PIPE);
    proc.communicate_utf8_async(null,null,(p,res)=>{
      if(this.closed||ticket!==this.ticket)return;
      this.busy=false;this.mutating=false;
      try {
        const [,out]=p.communicate_utf8_finish(res);
        const data=JSON.parse(out);
        this.owner=data.owner;
        if(args[0]==='add' && this.entry.get_text().trim()===args[2])this.entry.set_text('');
        this.composer.visible=!!data.signed;
        this.header.set_text(data.signed?'Today  ·  '+data.today:'Today');
        const extra=(data.total||0)-(data.tasks||[]).length;
        this.openList.set_label(extra>0?'Open task list · '+extra+' more ↗':'Open task list ↗');
        if(this.last===out)return;
        this.last=out;
        this.rows.destroy_all_children();
        if(!data.signed || !data.tasks.length)this.rows.add_child(new St.Label({text:data.signed?'No tasks yet':'Open Today and sign in'}));
        (data.tasks||[]).forEach(t=>{
          const row=new St.BoxLayout({style:'spacing:8px;padding:3px 0;'});
          const box=new St.Button({label:t.done?'✓':'',can_focus:true,
            accessible_name:(t.done?'Reopen ':'Complete ')+t.title,
            style:'width:24px;height:24px;border-radius:8px;border:1px solid #d9ed90;color:#171b15;background-color:'+(t.done?'#d9ed90':'rgba(20,24,20,0.4)')+';'});
          const text=new St.Label({text:t.title,x_expand:true,y_align:Clutter.ActorAlign.CENTER,style:'color:'+(t.done?'#c4c7c0':'white')+';'});
          text.clutter_text.ellipsize=imports.gi.Pango.EllipsizeMode.END;
          const due=new St.Label({text:t.due===data.today?'Today':t.due.slice(5),y_align:Clutter.ActorAlign.CENTER,
            style:'font-size:11px;color:'+(t.due<data.today&&!t.done?'#ffb59d':'#e2e4dc')+';'});
          box.connect('clicked',()=>this.run(['toggle',data.owner,t.id]));
          [box,text,due].forEach(w=>row.add_child(w));
          this.rows.add_child(row);
          if(args[0]==='toggle' && t.id===args[2]){
            row.opacity=150;
            Tweener.addTween(row,{opacity:255,time:0.18,transition:'easeOutQuad'});
            if(t.done && this.sound)Main.soundManager.playSound(0,'complete');
          }
        });
      } catch(e){this.header.set_text('Today · refresh failed');}
    });
  }
  on_desklet_removed(){this.closed=true;if(this.timer)Mainloop.source_remove(this.timer);this.settings.finalize();}
}
function main(metadata,desklet_id){return new TodayDesklet(metadata,desklet_id);}
