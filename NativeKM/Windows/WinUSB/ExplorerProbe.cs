// One-shot, non-elevated desktop acceptance. No path arguments or clipboard logging.
using System;
using System.IO;
using System.Threading;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using System.Security.Cryptography;
using System.Text;
using System.Linq;

class ExplorerProbe {
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern IntPtr FindWindow(string cls,string title);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out int pid);
    [DllImport("user32.dll")] static extern IntPtr GetDlgItem(IntPtr h,int id);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h,StringBuilder b,int size);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr h,int msg,IntPtr w,StringBuilder l);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h,int msg,IntPtr w,IntPtr l);
    delegate bool Visit(IntPtr h,IntPtr arg);
    [DllImport("user32.dll")] static extern bool EnumWindows(Visit f,IntPtr arg);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr h,Visit f,IntPtr arg);
    [StructLayout(LayoutKind.Sequential)] struct Point {public int x,y;}
    [DllImport("user32.dll")] static extern bool GetCursorPos(out Point p);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] static extern bool OpenClipboard(IntPtr w);
    [DllImport("user32.dll")] static extern bool CloseClipboard();
    [DllImport("user32.dll")] static extern IntPtr GetClipboardData(uint type);
    [DllImport("kernel32.dll")] static extern IntPtr GlobalLock(IntPtr h);
    [DllImport("kernel32.dll")] static extern bool GlobalUnlock(IntPtr h);
    [DllImport("kernel32.dll")] static extern UIntPtr GlobalSize(IntPtr h);
    static void ImageHeader(string token){
        Check(OpenClipboard(IntPtr.Zero));
        try{
            var h=GetClipboardData(8);
            if(h==IntPtr.Zero){File.WriteAllText(token+".format","absent");return;}
            var n=GlobalSize(h).ToUInt64();
            Check(n>=40);
            var ptr=GlobalLock(h);
            try{
                Check(ptr!=IntPtr.Zero && Marshal.ReadInt32(ptr,4)==513 && Math.Abs(Marshal.ReadInt32(ptr,8))==257);
                File.WriteAllText(token+".format",String.Format("header={0} bpp={1} compression={2} size={3} allocation={4}",
                    Marshal.ReadInt32(ptr),Marshal.ReadInt16(ptr,14),Marshal.ReadInt32(ptr,16),Marshal.ReadInt32(ptr,20),n));
            }finally{GlobalUnlock(h);}
        }finally{CloseClipboard();}
    }
    static string stage="start",status;
    static void Check(bool ok){if(!ok)throw new Exception();}
    static void Wait(Func<bool> done){
        for(int i=0;i<360;i++){if(done())return;Thread.Sleep(125);}
        throw new Exception();
    }
    static bool Dialog(Process p,string question){
        bool clicked=false;
        EnumWindows((h,x)=>{
            int id;GetWindowThreadProcessId(h,out id);
            if(id!=p.Id)return true;
            var title=new StringBuilder(80);GetWindowText(h,title,80);
            if(title.ToString()!="NativeKM")return true;
            bool match=false;
            EnumChildWindows(h,(child,y)=>{
                var b=new StringBuilder(1024);
                SendMessage(child,13,(IntPtr)b.Capacity,b);
                if(b.ToString().Replace("\r","")==question)match=true;
                return true;
            },IntPtr.Zero);
            var yes=GetDlgItem(h,6);
            if(match && yes!=IntPtr.Zero)clicked=PostMessage(yes,0xf5,IntPtr.Zero,IntPtr.Zero);
            return !clicked;
        },IntPtr.Zero);
        return clicked;
    }
    static void TraceRoute(Process peer,string token){
        int lines=0;
        peer.OutputDataReceived+=(sender,e)=>{
            if(e.Data==null || lines>=48)return;
            if(System.Text.RegularExpressions.Regex.IsMatch(e.Data,
                @"^W6 windows (route=[0-3] seq=[0-9]{1,10}|stopped stage=[A-Za-z]+ pulses=[0-9]{1,10} reason=[A-Za-z0-9]+ error=[0-9]{1,10})$")){
                ++lines;
                try{File.AppendAllText(token+".route",e.Data+Environment.NewLine);}catch(IOException){}
            }
        };
        peer.BeginOutputReadLine();
    }
    [STAThread] static int Main(string[] args){
        bool resident=args.Length==3 && args[2]=="resident";
        bool keys=resident && args[1]=="keys";
        if((args.Length!=2 && !resident) || !System.Text.RegularExpressions.Regex.IsMatch(args[0],"^[0-9a-f]{8}$") ||
            (!keys && args[1]!="mac" && args[1]!="win"))return 2;
        string token="W5-"+args[0], root=Path.GetFullPath(token);
        status=token+".result";
        bool sending=args[1]=="mac";
        string leaf=token+"+1.bin", path=Path.Combine(root,leaf);
        var data=new byte[resident && !keys && !sending ? 16777233:1048593];
        for(int i=0;i<data.Length;i++)data[i]=(byte)(i*31+(sending?73:19));
        dynamic window=null;
        Process peer=null;
        try{
            Check(!Directory.Exists(root) && !File.Exists(status));
            Directory.CreateDirectory(root);
            if(sending)using(var file=File.Open(path,FileMode.CreateNew,FileAccess.Write))file.Write(data,0,data.Length);
            IntPtr hwnd=IntPtr.Zero;
            if(!keys){
            stage="folder";
            dynamic shell=Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application"));
            shell.Explore(root);
            Wait(()=>{
                foreach(dynamic w in shell.Windows()){
                    try{if(String.Equals((string)w.Document.Folder.Self.Path,root,StringComparison.OrdinalIgnoreCase)){window=w;return true;}}
                    catch(COMException){}
                }
                return false;
            });
            hwnd=(IntPtr)(int)window.HWND;
            }
            stage="launch";
            peer=Process.Start(new ProcessStartInfo(Path.GetFullPath("NativeKM.exe"),resident?"--resident":"--file-to-"+args[1]+" "+args[0]){
                UseShellExecute=false,CreateNoWindow=true,RedirectStandardOutput=true,RedirectStandardError=true
            });
            if(resident)TraceRoute(peer,token);
            if(resident)File.WriteAllText(token+".pid",peer.Id.ToString());
            string question="Receive one file from Mac to the clipboard?";
            if(resident && !keys){
                if(sending){
                    stage="textRead";
                    Wait(()=>Clipboard.GetText()==token+" Mac 中文");
                    Clipboard.SetText(token+" Win 中文");
                    File.WriteAllText(token+".text","ok");
                    stage="imageRead";
                    Wait(()=>Clipboard.ContainsImage());
                    using(var bitmap=new System.Drawing.Bitmap(Clipboard.GetImage())){
                        Check(bitmap.Width==513 && bitmap.Height==257 && bitmap.GetPixel(100,100).R>230 && bitmap.GetPixel(100,100).B<25);
                    }
                    using(var bmp=new System.Drawing.Bitmap(513,257)){
                        using(var g=System.Drawing.Graphics.FromImage(bmp))g.Clear(System.Drawing.Color.Blue);
                        Clipboard.SetImage(bmp);
                    }
                    ImageHeader(token);
                    File.WriteAllText(token+".image","ok");
                }
                stage="waitDirect";
                Wait(()=>File.Exists(token+".act"));
                Check(window.Document.Folder.Self.Path==root);
                if(sending)window.Document.SelectItem(window.Document.Folder.ParseName(leaf),29);
                SetForegroundWindow(hwnd);
                Wait(()=>GetForegroundWindow()==hwnd);
                Thread.Sleep(450);
                Check(GetForegroundWindow()==hwnd && window.Document.Folder.Self.Path==root);
                if(sending){
                    Check(window.Document.SelectedItems().Count==1 && window.Document.SelectedItems().Item(0).Path==path);
                    SendKeys.SendWait("^c");
                    Wait(()=>Clipboard.GetFileDropList().Count==1 && Clipboard.GetFileDropList()[0]==path);
                }else{
                    Check(Directory.GetFileSystemEntries(root).Length==0);
                    stage="directPaste";
                    Point before,now;
                    Check(GetCursorPos(out before));
                    SendKeys.SendWait("^v");
                    bool mouse=false,control=false;
                    Thread.Sleep(70);
                    for(int i=0;i<4500 && !File.Exists(path);i++){
                        Check(GetCursorPos(out now));
                        mouse |= now.x!=before.x;
                        control |= GetAsyncKeyState(0x11)<0;
                        Thread.Sleep(5);
                    }
                    Wait(()=>File.Exists(path) && new FileInfo(path).Length==data.Length);
                    File.WriteAllText(token+".hid",mouse && control?"both":mouse?"mouse":control?"control":"none");
                    Thread.Sleep(300);
                    var received=Clipboard.GetFileDropList();
                    Check(received.Count==1 && Path.GetFileName(received[0])==leaf &&
                          String.Equals(received[0],path,StringComparison.OrdinalIgnoreCase));
                    Verify(received[0],data);
                    Verify(path,data);
                }
                File.WriteAllText(token+".acted","ok");
            }else if(sending){
                stage="explorerCopy";
                string line;
                do{
                    line=peer.StandardOutput.ReadLine();
                    Check(line!=null);
                }while(resident && line!="Copy one local file in Explorer now.");
                Check(line=="Copy one local file in Explorer now.");
                window.Document.SelectItem(window.Document.Folder.ParseName(leaf),29);
                SetForegroundWindow(hwnd);
                Wait(()=>GetForegroundWindow()==hwnd);
                Check(window.Document.SelectedItems().Count==1 && window.Document.SelectedItems().Item(0).Path==path);
                SendKeys.SendWait("^c");
                question="Send this file to Mac?\n"+path;
            }
            stage="confirmation";
            if(!resident)Wait(()=>{Check(!peer.HasExited);return Dialog(peer,question);});
            stage="link";
            if(keys){
                for(int i=0;i<1600 && !File.Exists(token+".sent");i++){
                    Check(!peer.HasExited);
                    if(File.Exists(token+".reopen") && !File.Exists(token+".reopened")){
                        // Only our own test child. Request orderly application exit, never a device reset.
                        var handle=FindWindow("NativeKM.Resident","NativeKM");
                        int owner;GetWindowThreadProcessId(handle,out owner);
                        Check(handle!=IntPtr.Zero && owner==peer.Id && PostMessage(handle,16,IntPtr.Zero,IntPtr.Zero));
                        Check(peer.WaitForExit(18000) && peer.ExitCode==0);
                        var start=peer.StartInfo;
                        peer.Dispose();
                        Thread.Sleep(11500);
                        peer=Process.Start(start);
                        TraceRoute(peer,token);
                        File.WriteAllText(token+".pid",peer.Id.ToString());
                        File.WriteAllText(token+".reopened","ok");
                    }
                    Thread.Sleep(125);
                }
                Check(File.Exists(token+".sent"));
            }else if(resident)Wait(()=>File.Exists(token+".sent"));
            else Check(peer.WaitForExit(120000) && peer.ExitCode==0);
            if(!sending && !keys && !resident){
                stage="clipboard";
                var copy=Clipboard.GetFileDropList();
                Check(copy.Count==1 && Path.GetFileName(copy[0])==leaf);
                Check(Path.GetDirectoryName(copy[0]).StartsWith(Path.GetTempPath()+"NativeKM-",StringComparison.OrdinalIgnoreCase));
                Verify(copy[0],data);
                stage="explorerPaste";
                SetForegroundWindow(hwnd);
                Wait(()=>GetForegroundWindow()==hwnd);
                Check(window.Document.Folder.Self.Path==root && Directory.GetFileSystemEntries(root).Length==0);
                var current=Clipboard.GetFileDropList();
                Check(current.Count==1 && current[0]==copy[0] && GetForegroundWindow()==hwnd);
                SendKeys.SendWait("^v");
                Wait(()=>File.Exists(path) && new FileInfo(path).Length==data.Length);
                Thread.Sleep(300);
            }
            if(!keys){
            stage="disk";
            Check(Directory.GetFiles(root).Select(f=>Path.GetFileName(f)).Single()==leaf);
            Verify(path,data);
            }
            if(resident){
                stage="tray";
                var tray=FindWindow("NativeKM.Resident","NativeKM");
                int id;
                GetWindowThreadProcessId(tray,out id);
                Check(tray!=IntPtr.Zero && id==peer.Id);
                stage="request";
                Check(PostMessage(tray,16,IntPtr.Zero,IntPtr.Zero));
                stage="quitWait";
                Check(peer.WaitForExit(45000));
                stage="quitCode";
                Check(peer.ExitCode==0);
            }
            File.WriteAllText(status,"ok");
            return 0;
        }catch{
            if(peer!=null && peer.HasExited){
                var error=peer.StandardError.ReadToEnd();
                var match=System.Text.RegularExpressions.Regex.Match(error,"^FAIL ([a-zA-Z]{1,24}) error=");
                if(match.Success)stage=match.Groups[1].Value;
            }
            if(stage=="copyOnly"){
                var stream=Clipboard.GetData("Preferred DropEffect") as System.IO.MemoryStream;
                if(stream==null)stage="effectAbsent";
                else if(stream.Length>=4){
                    uint effect=BitConverter.ToUInt32(stream.ToArray(),0);
                    stage=effect==5?"copyLink":effect==2?"move":effect==1?"copy":"effectOther";
                }
            }
            if(stage=="restricted"){
                if(Clipboard.ContainsData("FileGroupDescriptorW"))stage+="Wide";
                if(Clipboard.ContainsData("FileGroupDescriptor"))stage+="Ansi";
                if(Clipboard.ContainsData("FileContents"))stage+="Stream";
                if(Clipboard.ContainsData("ExcludeClipboardContentFromMonitorProcessing"))stage+="Hidden";
                if(Clipboard.ContainsData("Clipboard Viewer Ignore"))stage+="Ignore";
            }
            File.WriteAllText(status,stage);
            return 1;
        }finally{
            if(peer!=null && !peer.HasExited)peer.Kill();
            try{if(window!=null && window.Document.Folder.Self.Path==root)window.Quit();}catch{}
        }
    }
    static void Verify(string file,byte[] data){
        Check((File.GetAttributes(file)&FileAttributes.ReparsePoint)==0 && new FileInfo(file).Length==data.Length);
        using(var h=SHA256.Create())
        using(var stream=File.OpenRead(file))Check(h.ComputeHash(stream).SequenceEqual(h.ComputeHash(data)));
    }
}
