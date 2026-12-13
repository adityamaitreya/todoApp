"""Create standard Flutter runners, then install this app's native integrations."""
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]

def patch(path, marker, replacement):
    contents = path.read_text()
    if replacement in contents:
        return
    if marker not in contents:
        raise SystemExit(f"Unsupported Flutter runner in {path}. Missing {marker!r}.")
    path.write_text(contents.replace(marker, replacement, 1))

def main():
    if not shutil.which("flutter"):
        raise SystemExit("Install Flutter stable and add its bin directory to PATH first.")
    with tempfile.TemporaryDirectory() as tmp:
        project = Path(tmp) / "todo_app"
        subprocess.run(["flutter","create","--no-pub","--platforms=android,linux",
                        "--org","dev.aditya",str(project)],check=True)
        for platform in ("android","linux"):
            if not (root/platform).exists():
                shutil.copytree(project/platform,root/platform)
        if not (root/".metadata").exists():
            shutil.copy2(project/".metadata",root/".metadata")
    shutil.copy2(root/"linux-integration/my_application.cc",root/"linux/runner/my_application.cc")
    app=root/"android/app"
    src=app/"src/main"
    manifest=src/"AndroidManifest.xml"
    patch(manifest,"    <application", '    <uses-permission android:name="android.permission.INTERNET"/>\n    <application')
    patch(manifest,"</application>",'''    <receiver android:name=".TodayWidget" android:exported="false" android:label="Today">
            <intent-filter><action android:name="android.appwidget.action.APPWIDGET_UPDATE"/></intent-filter>
            <meta-data android:name="android.appwidget.provider" android:resource="@xml/today_info"/>
        </receiver>
    </application>''')
    patch(manifest, "        </activity>", '            <meta-data android:name="flutter_deeplinking_enabled" android:value="false"/>\n            <intent-filter>\n                <action android:name="android.intent.action.VIEW"/>\n                <category android:name="android.intent.category.DEFAULT"/>\n                <category android:name="android.intent.category.BROWSABLE"/>\n                <data android:scheme="dev.aditya.today" android:host="auth" android:path="/callback"/>\n            </intent-filter>\n        </activity>')
    if 'android.permission.POST_NOTIFICATIONS' not in manifest.read_text():
        patch(manifest, '    <application', '    <uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>\n    <application')
    contents = manifest.read_text()
    manifest.write_text(contents.replace('android:label="todo_app"', 'android:label="@string/app_name"'))
    gradle=app/"build.gradle.kts"
    if not gradle.exists():
        raise SystemExit("A Kotlin DSL Flutter Android runner is required. Use Flutter 3.32 or newer.")
    with_dep='dependencies { implementation("androidx.work:work-runtime-ktx:2.9.1") }'
    if with_dep not in gradle.read_text():
        with gradle.open("a") as f:
            f.write("\n"+with_dep+"\n")
    native=root/"android-widget"
    kotlin=src/"kotlin/dev/aditya/todo_app"
    kotlin.mkdir(parents=True,exist_ok=True)
    for source in native.glob("*.kt"):
        shutil.copy2(source,kotlin/source.name)
    shutil.copytree(native/"res",src/"res",dirs_exist_ok=True)
    subprocess.run(["flutter","pub","get"],cwd=root,check=True)

if __name__=="__main__":
    main()
