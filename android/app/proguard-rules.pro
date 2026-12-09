# Room 2.6.1 constructs the generated WorkManager database through reflection.
-keep class androidx.work.impl.WorkDatabase_Impl {
    public <init>();
}
