# Release shrinking (R8) rules for Lumen TV.

# WorkManager's Room database is created by reflection through its no-argument
# constructor. Room 2.6's own rule names the class but not the constructor, and
# AGP 9's R8 no longer keeps constructors on its own: without this the app
# crashes at launch (NoSuchMethodException: WorkDatabase_Impl.<init>).
-keep class * extends androidx.room.RoomDatabase { <init>(); }

# Classes Android or WorkManager create by reflection.
-keep class com.lumentv.lumen_tv.TvHomeWorker {
    <init>(android.content.Context, androidx.work.WorkerParameters);
}
-keep class * extends androidx.work.ListenableWorker {
    <init>(android.content.Context, androidx.work.WorkerParameters);
}
-keep class * extends androidx.work.InputMerger { <init>(); }
-keep class com.lumentv.lumen_tv.TvArtProvider { <init>(); }
-keep class com.lumentv.lumen_tv.MainActivity { <init>(); }
