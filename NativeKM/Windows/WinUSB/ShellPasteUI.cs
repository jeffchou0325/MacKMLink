// Only interact with the Explorer window opened for this empty test directory.
using System;
using System.IO;
using System.Linq;
using System.Threading;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows.Automation;
using System.Windows.Forms;
using System.Security.Cryptography;
class ShellPasteUI {
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h,uint msg,IntPtr w,IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr FindWindow(string cls,string title);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w,out int p);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [StructLayout(LayoutKind.Sequential)]struct Rect{public int l,t,r,b;}
    [DllImport("user32.dll")]static extern bool GetWindowRect(IntPtr h,out Rect r);
    [DllImport("user32.dll")]static extern bool IsChild(IntPtr h,IntPtr c);
    delegate bool Visit(IntPtr h,IntPtr p);
    [DllImport("user32.dll")]static extern bool EnumChildWindows(IntPtr h,Visit f,IntPtr p);
    [DllImport("user32.dll")]static extern int GetClassName(IntPtr h,System.Text.StringBuilder s,int len);
    [DllImport("user32.dll")]static extern IntPtr GetAncestor(IntPtr h,uint f);
    static string dir=Path.GetFullPath("KM-Paste-Test"), leaf="KM-Paste+Probe.bin";
    static string dest=Path.Combine(dir,leaf);
    static IntPtr hwnd;
    static int pid;
    static string step="init";
    static void Log(string s){File.AppendAllText("probe.txt",s+"\r\n");}
    static void Check(bool b,string label){step=label;if(!b)throw new Exception();}
    static void Wait(Func<bool> cond,string label){
        step=label;Log("wait "+label);
        for(int i=0;i<80;i++){if(cond())return;Thread.Sleep(125);}
        Check(false,label);
    }
    [DllImport("user32.dll")]static extern bool EnumWindows(Visit f,IntPtr arg);
    static IntPtr Folder(){
        IntPtr result=IntPtr.Zero;
        EnumWindows((h,a)=>{
            var cls=new System.Text.StringBuilder(64);
            GetClassName(h,cls,64);
            if(!IsWindowVisible(h) || cls.ToString()!="CabinetWClass")return true;
            int id;GetWindowThreadProcessId(h,out id);
            if(Process.GetProcessById(id).ProcessName!="explorer")return true;
            try{
                var w=AutomationElement.FromHandle(h);
                if(!w.Current.Name.Contains("KM-Paste-Test"))return true;
                var bars=w.FindAll(TreeScope.Descendants,new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.ToolBar));
                foreach(AutomationElement bar in bars){
                    if(bar.Current.Name.EndsWith(dir,StringComparison.OrdinalIgnoreCase)){
                        result=h;return false;
                    }
                }
            }catch(ElementNotAvailableException){}
            return true;
        },IntPtr.Zero);
        return result;
    }
    static bool Front(){return hwnd!=IntPtr.Zero && GetForegroundWindow()==hwnd && Folder()==hwnd;}
    static AutomationElement Find(AutomationElement root,ControlType type,params string[] names){
        var all=root.FindAll(TreeScope.Descendants,new PropertyCondition(AutomationElement.ControlTypeProperty,type));
        foreach(AutomationElement e in all){
            string n=e.Current.Name.Split('\t','(', '（','\n')[0].Replace("&","").Trim();
            if(names.Contains(n) && e.Current.IsEnabled && !e.Current.IsOffscreen)return e;
        }
        return null;
    }
    static void Invoke(AutomationElement e){
        Check(e!=null && e.Current.ProcessId==pid,"invokeOwner");
        ((InvokePattern)e.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
    }
    static IntPtr Menu(){
        var h=FindWindow("#32768",null);int id;
        GetWindowThreadProcessId(h,out id);
        return id==pid && IsWindowVisible(h)?h:IntPtr.Zero;
    }
    static AutomationElement Context(){
        Check(Front() && Menu()==IntPtr.Zero,"contextFocus");
        Log("find controls");
        var root=AutomationElement.FromHandle(hwnd);
        var list=root.FindFirst(TreeScope.Descendants,new OrCondition(new PropertyCondition(AutomationElement.AutomationIdProperty,"ItemsView"),new PropertyCondition(AutomationElement.ClassNameProperty,"UIItemsView")));
        Check(list!=null,"itemsView");
        var r=list.Current.BoundingRectangle;
        Check(r.Width>100 && r.Height>100,"point");
        IntPtr view=IntPtr.Zero;
        EnumChildWindows(hwnd,(h,arg)=>{
            var name=new System.Text.StringBuilder(64);
            GetClassName(h,name,64);
            if(name.ToString()=="SHELLDLL_DefView" && IsWindowVisible(h))view=h;
            return true;
        },IntPtr.Zero);
        Rect rect;
        Check(view!=IntPtr.Zero,"view");
        Check(GetWindowRect(view,out rect) && rect.b-rect.t>120 && rect.r-rect.l>120,"viewRect");
        Check(Front() && IsChild(hwnd,view) && list.FindAll(TreeScope.Descendants,new PropertyCondition(SelectionItemPattern.IsSelectedProperty,true)).Count==0,"viewTarget");
        int x=(rect.r+rect.l)/2,y=rect.b-65;
        var point=new IntPtr((y<<16)|(x&65535));
        Log("Explorer background context");
        Check(PostMessage(view,0x007b,view,point),"contextMessage");
        Wait(()=>Menu()!=IntPtr.Zero,"menu");
        Thread.Sleep(450);
        var paste=Find(AutomationElement.FromHandle(Menu()),ControlType.MenuItem,"貼上","Paste","粘贴");
        Log("enabled="+(paste!=null));
        Check(paste!=null,"pasteEnabled");
        return paste;
    }
    static bool Active(){
        var h=GetForegroundWindow();
        return h==hwnd || (h!=IntPtr.Zero && h==Menu());
    }
    static void Dismiss(){
        Log("dismiss owner="+(GetForegroundWindow()==hwnd)+" popup="+(GetForegroundWindow()==Menu()));
        if(Menu()!=IntPtr.Zero && Active()){
            SendKeys.SendWait("{ESC}");
            Thread.Sleep(200);
            if(Menu()!=IntPtr.Zero && Active())SendKeys.SendWait("{ESC}");
        }
        Wait(()=>Menu()==IntPtr.Zero,"menuClose");
    }
    static AutomationElement Toolbar(){
        Check(Front(),"toolbarFocus");
        Log("find controls");
        var root=AutomationElement.FromHandle(hwnd);
        var b=Find(root,ControlType.Button,"貼上","Paste","粘贴");
        if(b!=null)return b;
        var tab=root.FindAll(TreeScope.Descendants,new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.TabItem)).Cast<AutomationElement>()
            .FirstOrDefault(e=>e.Current.IsEnabled && (e.Current.Name.StartsWith("常用") || e.Current.Name.StartsWith("Home") || e.Current.Name.StartsWith("主页")));
        Log("home="+(tab!=null)+" active="+Front());
        Check(tab!=null && Front(),"homeTab");
        step="homeAccessKey";
        SendKeys.SendWait("%h");
        Thread.Sleep(450);
        var current=GetForegroundWindow();
        if(current!=hwnd && GetAncestor(current,3)==hwnd){
            var popup=Find(AutomationElement.FromHandle(current),ControlType.Button,"貼上","Paste","粘贴");
            if(popup!=null)return popup;
        }
        return Find(AutomationElement.FromHandle(hwnd),ControlType.Button,"貼上","Paste","粘贴");
    }
    static bool Match(byte[] data){
        try{return File.Exists(dest) && (File.GetAttributes(dest)&FileAttributes.ReparsePoint)==0 &&
            new FileInfo(dest).Length==data.Length && File.ReadAllBytes(dest).SequenceEqual(data);}
        catch(IOException){return false;}
    }
    static void Trial(string id){
        bool clash=id=="3";
        byte[] bytes=new byte[1048593],original={3,2,1};
        for(int i=0;i<bytes.Length;i++)bytes[i]=(byte)(i*31+73);
        Check(Front() && Directory.GetFileSystemEntries(dir).Length==0,"exclusive");
        if(clash)using(var f=File.Open(dest,FileMode.CreateNew,FileAccess.Write))f.Write(original,0,original.Length);
        var p=Process.Start(new ProcessStartInfo(Path.GetFullPath("Source.exe"),id){UseShellExecute=false});
        string failure=null;
        try{
            Wait(()=>File.Exists(id+".ready") || p.HasExited,"sourceStart");
            Check(!p.HasExited,"sourceExit");
            Thread.Sleep(500);
            if(!Front())SetForegroundWindow(hwnd);
            Wait(Front,"sourceFocus");
            if(id=="1"){

                Context();Dismiss();Thread.Sleep(500);
                Check(!File.Exists(id+".early") && !File.Exists(id+".requested") && !File.Exists(dest),"early");
                Log("PASS menu open and dismiss without content");
            }
            Log("action "+id);
            var action=id=="2"?Toolbar():Context();
            Log("gesture candidate="+(action!=null)+" active="+Active()+" ribbonOwned="+(GetAncestor(GetForegroundWindow(),3)==hwnd));
            Check(action!=null && !File.Exists(id+".early") && (Active() || (id=="2" && GetAncestor(GetForegroundWindow(),3)==hwnd)),"gesture");
            File.WriteAllText(id+".invoke","1");
            Invoke(action);
            if(clash){
                Wait(()=>{
                    var h=GetForegroundWindow();int who;GetWindowThreadProcessId(h,out who);
                    if(h==hwnd || who!=pid)return false;
                    var box=AutomationElement.FromHandle(h);
                    var label=box.FindFirst(TreeScope.Descendants,new PropertyCondition(AutomationElement.NameProperty,leaf));
                    if(label==null && !box.FindAll(TreeScope.Descendants,new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Text)).Cast<AutomationElement>().Any(e=>e.Current.Name.Contains(leaf)))return false;
                    var skip=Find(box,ControlType.Button,"略過此檔案","跳過此檔案","Skip this file","跳过该文件","取消","Cancel");
                    if(skip==null)return false;
                    Invoke(skip);return true;
                },"collisionDialog");
                Thread.Sleep(600);Check(Match(original),"sentinel");
                Log("PASS collision skipped original unchanged");
            }else{
                Wait(()=>Match(bytes),"disk");
                Check(File.Exists(id+".requested") && !File.Exists(id+".early"),"timing");
                using(var sha=SHA256.Create())Check(sha.ComputeHash(bytes).SequenceEqual(sha.ComputeHash(File.ReadAllBytes(dest))),"digest");
                Log("PASS "+(id=="1"?"context":"toolbar")+" bytes=1048593 sha256=match");
            }
        }catch(Exception ex){failure=step+" "+ex.GetType().Name;}
        finally{
            if(id=="2" && failure=="gesture" && GetAncestor(GetForegroundWindow(),3)==hwnd)SendKeys.SendWait("{ESC}");
            if(Menu()!=IntPtr.Zero && Active())PostMessage(hwnd,0x001f,IntPtr.Zero,IntPtr.Zero);
            File.WriteAllText(id+".stop","1");
            Check(p.WaitForExit(6000) && p.ExitCode==0,"sourceStop");
            Log("case="+id+" early="+File.Exists(id+".early")+" requested="+File.Exists(id+".requested")+" asyncObserved="+File.Exists(id+".async"));
            if(Match(clash?original:bytes))File.Delete(dest);
        }
        if(failure!=null)Check(false,failure);
    }
    [STAThread]static int Main(){
        SetProcessDPIAware();Log("started");
        int failures=0;
        try{
            Check(!Directory.Exists(dir) && !File.Exists(dest),"newFolder");
            Directory.CreateDirectory(dir);
            Log("opening");
            Process.Start(new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),"explorer.exe"),"/n,\""+dir+"\""){UseShellExecute=false});
            Wait(()=> (hwnd=Folder())!=IntPtr.Zero,"folder");
            GetWindowThreadProcessId(hwnd,out pid);
            Thread.Sleep(1200);
            SetForegroundWindow(hwnd);
            if(!Front())try{AutomationElement.FromHandle(hwnd).SetFocus();}catch{}
            Wait(Front,"foreground");
            foreach(var id in File.Exists("remaining.flag")?new[]{"2","3"}:new[]{"1","2","3"}){
                if(!Front())SetForegroundWindow(hwnd);
                Wait(Front,"betweenCases");
                try{Trial(id);}catch{Log("FAIL "+id+" "+step);failures++;}
                if(Directory.GetFileSystemEntries(dir).Length!=0)break;
                Thread.Sleep(500);
            }
        }catch{Log("FAIL "+step);failures++;}
        finally{
            if(hwnd!=IntPtr.Zero && Folder()==hwnd)PostMessage(hwnd,16,IntPtr.Zero,IntPtr.Zero);
        }
        return failures==0?0:1;
    }
}
