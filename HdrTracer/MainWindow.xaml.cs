using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Threading;
using HdrTracer.Core;
using System.Runtime.InteropServices;
using System.Windows.Input;
using System.Threading;

using Loc = HdrTracer.Core.Localization;
using Button = System.Windows.Controls.Button;
using Clipboard = System.Windows.Clipboard;
using ListViewItem = System.Windows.Controls.ListViewItem;
using MessageBox = System.Windows.MessageBox;
using KeyEventArgs = System.Windows.Input.KeyEventArgs;
using ContextMenu = System.Windows.Controls.ContextMenu;
using MenuItem = System.Windows.Controls.MenuItem;

namespace HdrTracer.App;

public partial class MainWindow : Window
{
    public ColumnWidths Cols { get; } = new();

    private readonly MultiDriveIndex _multi = new();
    private readonly SearchEngine _engine = new();
    private readonly DriveWatcher _watcher = new();

    private readonly DispatcherTimer _debounceTimer;
    private CancellationTokenSource? _searchCts;
    private long _searchSequence;
    private const int MaxDisplayResults = 1_000_000;
    private bool _resultsCapped;

    private bool _contextMenuOpen;

    private readonly Dictionary<(HdrTracer.Core.FileIndex Index, int Entry), long> _recentlyDeletedEntries = new();

    private const long RecentlyDeletedTtlMs = 5000;

    private enum SortColumn { Drive, Name, Path, Size, Date, Kind }
    private SortColumn _sortColumn = SortColumn.Name;
    private bool _sortAscending = true; 
    private int _sortVersion;
    private readonly List<MetadataPreloader> _preloaders = new();
    
    private readonly Dictionary<string, (ulong JournalId, uint VolumeSerial)> _cacheMeta = new();
    private readonly Dictionary<string, (ulong JournalId, long Usn)> _resumeUsn = new();

    private AppSettings _settings = AppSettings.Load();

    private TrayIconHelper? _trayIcon;
    private bool _reallyClose;

    private System.Windows.Point _dragStart;
    private bool _dragArmed;

    private GlobalHotkey? _globalHotkey;

    private const double ZoomMin = 0.5;
    private const double ZoomMax = 2.5;
    private const double ZoomStep = 0.1;

    private DateTime _ignoreIndexChangesUntil = DateTime.MinValue;
    private readonly DispatcherTimer _indexChangedDebounce;
    private readonly DispatcherTimer _metaRefreshTimer;
    private readonly DispatcherTimer _preloadResumeTimer;
    private long _lastSearchMs;  

    private string _lastSearchQuery = "";

    private int _runawayCount;

    private List<SearchResultRow>? _lastRows;
    private bool _bigSel;
    private int _bigCount;
    private SearchResultRow? _bigAnchor;
    private SearchResultRow? _bigEnd;
    private int _bigEndIndex = -1;
    private bool _pickedTagsEver;
    private int _pendingFocusRow = -1;
    private bool _focusingKeepBig;
    private VirtualizingStackPanel? _rowsPanel;
    private const string PickedTag = "P";

    private DateTime _runawayStart;

    public MainWindow()
    {
        InitializeComponent();

        LocationChanged += (_, _) => RepositionHistoryPopup();
        SizeChanged     += (_, _) => RepositionHistoryPopup();
        HistoryPopup.Opened += (_, _) => PinHistoryPopup();
        if (HistoryPopup.Child is FrameworkElement historyChild)
            historyChild.SizeChanged += (_, _) => PinHistoryPopupAfterLayout();

        StateChanged += MainWindow_StateChanged;
        StateChanged += (_, _) => UpdateHelperPoll();
        IsVisibleChanged += (_, _) => UpdateHelperPoll();
        ResultsList.PreviewMouseLeftButtonUp += ResultsList_PreviewMouseLeftButtonUp;
        ResultsList.PreviewMouseRightButtonDown += ResultsList_PreviewMouseRightButtonDown;
        ResultsList.LayoutUpdated += (_, _) => { if (_bigSel || _pickedTagsEver) RefreshPickedContainers(); };

        foreach (var b in new[] { MinimizeButton, MaximizeButton, CloseButton })
            b.PreviewMouseLeftButtonDown += TitleBarButton_PreviewMouseLeftButtonDown;

        _engine.HideHiddenSystemItems = !_settings.ShowHiddenSystemItems;
        _engine.ExcludedFolderNames = _settings.ExcludedFolders.ToArray();

        ApplySavedColumnWidths();

        if (Enum.TryParse<SortColumn>(_settings.SortColumn, out var savedSort))
            _sortColumn = savedSort;
        _sortAscending = _settings.SortAscending;

        RestoreWindowPlacement();

        _debounceTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(200) };
        _debounceTimer.Tick += DebounceTimer_Tick;

        _indexChangedDebounce = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(500) };
        _metaRefreshTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(300) };
        _metaRefreshTimer.Tick += (_, _) =>
        {
            _metaRefreshTimer.Stop();
            if (ResultsList.ItemsSource is not List<SearchResultRow> rows) return;
            bool bySize = _sortColumn == SortColumn.Size;
            bool keyed = bySize || _sortColumn == SortColumn.Date;
            bool keyChanged = false;
            foreach (var r in rows)
            {
                r.RefreshMetaIfChanged();
                if (keyed && !keyChanged && r.SortKeyChanged(bySize)) keyChanged = true;
            }
            if (string.IsNullOrEmpty(_lastSearchQuery) || SearchBox.Text != _lastSearchQuery) return;
            bool hasAttr = false;
            foreach (var t in _lastSearchQuery.Split(' ', StringSplitOptions.RemoveEmptyEntries))
                if (t.Length > 1 && (t[0] == '<' || t[0] == '>')) { hasAttr = true; break; }
            if (hasAttr || keyChanged)
            {
                _indexChangedDebounce.Stop();
                _indexChangedDebounce.Start();
            }
        };
        _footerNoticeTimer.Tick += (_, _) =>
        {
            _footerNoticeTimer.Stop();
            _footerNoticeUntil = DateTime.MinValue;   // 보호 해제

            // 선택이 있으면 선택 요약으로, 없으면 드라이브 총계로 돌아간다
            if (EffectiveSelectedCount > 0) UpdateSelectionSummary();
            else                                     UpdateFooterSummary();
        };

        _indexChangedDebounce.Tick += (_, _) =>
        {
            _indexChangedDebounce.Stop();

            // 검색어가 비어 있으면 하단은 드라이브 총계를 보여주는 상태다.
            // 재검색은 필요 없지만 파일이 늘거나 줄었으므로 총계는 갱신해야 한다.
            // (이 분기가 없으면 총계가 검색을 한 번 해야만 바뀐다)
            if (string.IsNullOrWhiteSpace(SearchBox.Text))
            {
                lock (_multi)
                {
                    foreach (var ix in _multi.GetActiveIndexes()) ix.PurgeOrphansIfNeeded();
                }
                UpdateFooterSummary();
                return;
            }

            if (string.IsNullOrEmpty(_lastSearchQuery)) return;
            
            if (SearchBox.Text != _lastSearchQuery) return;

            // 스크롤하는 중에는 재검색을 미룬다. 목록을 통째로 갈아끼우는 작업이라
            // 스크롤 도중에 끼어들면 손이 걸리는 것처럼 느껴진다.
            if (Environment.TickCount64 - _lastScrollTicks < 800)
            {
                _indexChangedDebounce.Start();
                return;
            }

            if (_contextMenuOpen)
            {
                _indexChangedDebounce.Start();
                return;
            }
            RunSearch(isAuto: true);
        };

        _preloadResumeTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(3000) };
        _preloadResumeTimer.Tick += (_, _) =>
        {
            _preloadResumeTimer.Stop();
            foreach (var p in _preloaders) p.Resume();
        };

        Loaded += MainWindow_Loaded;
        Closed += MainWindow_Closed;
        SourceInitialized += MainWindow_SourceInitialized;

        Deactivated += (_, _) =>
        {
            if (KnCurrent?.GetValue(null) is { } kn && KnAdorner?.GetValue(kn) is not null)
                _cueAfterRestore = Keyboard.FocusedElement;
            else if (_cueElement is not null)
                _cueAfterRestore = _cueElement;
        };

        PreviewLostKeyboardFocus += (_, e) =>
        {
            if (e.NewFocus is null && e.OldFocus is not null && IsFocusCueShown())
                _cueAfterRestore = e.OldFocus;
        };

        AddHandler(Keyboard.GotKeyboardFocusEvent, new KeyboardFocusChangedEventHandler((_, e) =>
        {
            if (_cueAfterRestore is not null && ReferenceEquals(e.NewFocus, _cueAfterRestore))
                ScheduleFocusCue(_cueAfterRestore);

            _cueElement = IsFocusCueShown() ? e.NewFocus : null;

            if (e.OldFocus is null) return;
            if (e.NewFocus is DependencyObject nd
                && ItemsControl.ContainerFromElement(ResultsList, nd) is ListViewItem { DataContext: SearchResultRow fr })
                _focusRowKey = (fr.SourceIndex, fr.EntryIndex);
            else if (e.NewFocus is not null && !ReferenceEquals(e.NewFocus, ResultsList) && !ReferenceEquals(e.NewFocus, this))
                _focusRowKey = null;
        }), true);

        bool firstActivated = false;
        Activated += (_, _) =>
        {
            if (firstActivated)
            {
                Dispatcher.BeginInvoke(new Action(() => FocusTrackedRow(allowScroll: true)),
                    System.Windows.Threading.DispatcherPriority.Input);
                RestoreFocusCueAfterMinimize();
                return;
            }
            firstActivated = true;
            Dispatcher.BeginInvoke(new Action(() =>
            {
                if (SearchBox.IsEnabled)
                {
                    SearchBox.Focus();
                    Keyboard.Focus(SearchBox);
                }
            }), System.Windows.Threading.DispatcherPriority.Input);
        };

        _watcher.DriveArrived += OnDriveArrived;
        _watcher.DriveRemoved += OnDriveRemoved;
        _watcher.DriveQueryRemove += OnDriveQueryRemove;

        _multi.SlotsChanged += () =>
            Dispatcher.BeginInvoke(UpdateFooterSummary);

        InputBindings.Add(new KeyBinding(
            new RelayCommand(_ => SettingsButton_Click(this, new RoutedEventArgs())),
            Key.OemComma, ModifierKeys.Control));

        InputBindings.Add(new KeyBinding(
            new RelayCommand(async _ => await RebuildIndex()),
            Key.F5, ModifierKeys.None));

        InputBindings.Add(new KeyBinding(
            new RelayCommand(_ => ZoomIn()),
            Key.OemPlus, ModifierKeys.Control));   
        InputBindings.Add(new KeyBinding(
            new RelayCommand(_ => ZoomIn()),
            Key.Add, ModifierKeys.Control));        
        
        for (int i = 0; i < 9; i++)
        {
            int idx = i;   
            InputBindings.Add(new KeyBinding(
                new RelayCommand(_ => RunPinnedSearch(idx)),
                Key.D1 + i, ModifierKeys.Control));
            InputBindings.Add(new KeyBinding(
                new RelayCommand(_ => RunPinnedSearch(idx)),
                Key.NumPad1 + i, ModifierKeys.Control));   
        }
        InputBindings.Add(new KeyBinding(
            new RelayCommand(_ => ZoomOut()),
            Key.OemMinus, ModifierKeys.Control));  
        InputBindings.Add(new KeyBinding(
            new RelayCommand(_ => ZoomOut()),
            Key.Subtract, ModifierKeys.Control));   
        InputBindings.Add(new KeyBinding(
            new RelayCommand(_ => ZoomReset()),
            Key.D0, ModifierKeys.Control));         
        InputBindings.Add(new KeyBinding(
            new RelayCommand(_ => ZoomReset()),
            Key.NumPad0, ModifierKeys.Control));    

        ApplyZoom(_settings.UiZoom);

        HdrTracer.Core.Localization.Current =
            HdrTracer.Core.Localization.FromCode(_settings.Language);

        ApplyLocalizedTexts();
    }

    private void MainWindow_SourceInitialized(object? sender, EventArgs e)
    {
        var src = HwndSource.FromHwnd(new WindowInteropHelper(this).Handle);
        _watcher.AttachTo(src);

        _taskbarCreatedMsg = RegisterWindowMessage("TaskbarCreated");
        src.AddHook(TaskbarCreatedHook);
        src.AddHook(MaximizeBoundsHook);

        if (_settings.GlobalHotkeyEnabled)
            RegisterGlobalHotkey();
    }

    private void UpdateHelperPoll()
        => UsnJournalMonitor.HelperPollMs = IsVisible && WindowState != WindowState.Minimized ? 100 : 500;

    private uint _taskbarCreatedMsg;
    private bool _scrollBarSizerAttached;

    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    private static extern uint RegisterWindowMessage(string lpString);

    private IntPtr TaskbarCreatedHook(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (_taskbarCreatedMsg != 0 && (uint)msg == _taskbarCreatedMsg)
        {
            _ = Dispatcher.BeginInvoke(new Action(RefreshTaskbarButton),
                    System.Windows.Threading.DispatcherPriority.Background);
        }
        return IntPtr.Zero;
    }

    private const int WM_GETMINMAXINFO = 0x0024;
    private const uint MONITOR_DEFAULTTONEAREST = 2;

    [StructLayout(LayoutKind.Sequential)]
    private struct NativePoint { public int X, Y; }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeRect { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    private struct MinMaxInfo
    {
        public NativePoint Reserved, MaxSize, MaxPosition, MinTrackSize, MaxTrackSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MonitorInfo
    {
        public int Size;
        public NativeRect Monitor, Work;
        public uint Flags;
    }

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint flags);

    [DllImport("user32.dll")]
    private static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);

    private IntPtr MaximizeBoundsHook(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg != WM_GETMINMAXINFO || lParam == IntPtr.Zero) return IntPtr.Zero;

        var monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        if (monitor == IntPtr.Zero) return IntPtr.Zero;

        var mi = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        if (!GetMonitorInfo(monitor, ref mi)) return IntPtr.Zero;

        var mmi = Marshal.PtrToStructure<MinMaxInfo>(lParam);
        mmi.MaxPosition.X = mi.Work.Left - mi.Monitor.Left;
        mmi.MaxPosition.Y = mi.Work.Top - mi.Monitor.Top;
        mmi.MaxSize.X = mi.Work.Right - mi.Work.Left;
        mmi.MaxSize.Y = mi.Work.Bottom - mi.Work.Top;
        Marshal.StructureToPtr(mmi, lParam, false);
        return IntPtr.Zero;
    }

    private void RefreshTaskbarButton()
    {
        try
        {
            bool wasVisible = Visibility == Visibility.Visible;
            ShowInTaskbar = false;
            ShowInTaskbar = wasVisible;   
        }
        catch { }
    }

    private void RegisterGlobalHotkey()
    {
        try
        {
            if (_globalHotkey is null)
            {
                _globalHotkey = new GlobalHotkey(this);
                _globalHotkey.Pressed += (_, _) => SummonWindow();
            }

            bool ok = _globalHotkey.Register(
                GlobalHotkey.Modifiers.Win | GlobalHotkey.Modifiers.Alt,
                0x53);   

            if (!ok)
                ShowFooterNotice(Loc.T("hotkey.fail"));
        }
        catch
        {
            ShowFooterNotice(Loc.T("hotkey.fail"));
        }
    }

    private void UnregisterGlobalHotkey()
    {
        try { _globalHotkey?.Unregister(); } catch { }
    }

    private void SummonWindow()
    {
        if (Visibility != Visibility.Visible) Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;

        Activate();
        _trayIcon?.ForceForegroundPublic();   
        Topmost = true;
        Topmost = false;
        Focus();
        SearchBox.Focus();
        SearchBox.SelectAll();
    }

    private void ToggleVisibility()
    {
        if (Visibility != Visibility.Visible || WindowState == WindowState.Minimized)
        {
            if (Visibility != Visibility.Visible) Show();
            if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;

            Activate();
            Topmost = true;
            Topmost = false;
            Focus();
            SearchBox.Focus();
            SearchBox.SelectAll();
        }
        else
        {
            if (_settings.MinimizeToTrayOnClose && _trayIcon is not null)
            {
                _trayIcon.HideWindow();
            }
            else
            {
                WindowState = WindowState.Minimized;
            }
        }
    }

    private bool _startupInitDone;
    private UpdateChecker.Release? _pendingUpdate;

    public void StartInBackground()
    {
        new WindowInteropHelper(this).EnsureHandle();
        MainWindow_Loaded(this, new RoutedEventArgs());
    }

    private async void MainWindow_Loaded(object sender, RoutedEventArgs e)
    {   
        if (_startupInitDone) return;
        _startupInitDone = true;

        var drives = DriveDetector.GetIndexableDrives(_settings.IndexRemovableDrives);

        if (drives.Count == 0)
        {
            StatusText.Text = Loc.T("status.noNtfs");
            StatusText.Foreground = System.Windows.Media.Brushes.OrangeRed;
            FooterText.Text = Loc.T("status.noDrive");
            SearchBox.IsEnabled = true;
            SearchBox.Focus();
            return;
        }

        FooterText.Text = Loc.T("status.building");

        foreach (var d in drives)
            _multi.AddSlot(new MultiDriveIndex.DriveSlot { DriveLetter = d });

        var totalSw = Stopwatch.StartNew();

        StartIndexingProgress();   
        var tasks = _multi.Slots.Select(slot => Task.Run(() => BuildOneDrive(slot))).ToArray();
        await Task.WhenAll(tasks);
        StopIndexingProgress();
        totalSw.Stop();

        foreach (var slot in _multi.Slots)
        {
            StartMonitorIfReady(slot, startRank: false);
            StartMetadataPreloader(slot);
        }

        try
        {
            _trayIcon = new TrayIconHelper(this);

            _trayIcon.PinnedSearchesProvider = () => _settings.PinnedSearches;
            _trayIcon.PinnedSearchRequested += (_, idx) =>
            {
                _trayIcon.ShowWindow();
                RunPinnedSearch(idx);
            };
            _trayIcon.SettingsRequested += (_, _) =>
            {
                _trayIcon.ShowWindow();
                SettingsButton_Click(this, new RoutedEventArgs());
            };
            _trayIcon.ExitRequested += (_, _) =>
            {
                _reallyClose = true;
                Close();
            };
        }
        catch (Exception ex)
        {
            System.Diagnostics.Debug.WriteLine($"트레이 아이콘 초기화 실패: {ex.Message}");
        }

        StatusBanner.Visibility = Visibility.Collapsed;
        UpdateFooterSummary();

        SearchBox.IsEnabled = true;

        foreach (var slot in _multi.Slots)
            if (slot.Index is { NameRankReady: false } rankIx) rankIx.StartNameRankBuild();
        
        _ = Dispatcher.BeginInvoke(new Action(() =>
        {
            if (!IsVisible) return;
            Activate();
            SearchBox.Focus();
            Keyboard.Focus(SearchBox);
        }), System.Windows.Threading.DispatcherPriority.Input);

        if (_settings.RestoreLastSearch && !string.IsNullOrWhiteSpace(_settings.LastSearchQuery))
        {
            SearchBox.Text = _settings.LastSearchQuery;
            SearchBox.CaretIndex = SearchBox.Text.Length;
            RunSearch();
        }

        _ = CheckForUpdateAsync();
    }

    private async Task CheckForUpdateAsync()
    {
        var release = await UpdateChecker.CheckAsync();
        if (release is null) return;
        _pendingUpdate = release;
        IsVisibleChanged += (_, _) => ShowPendingUpdate();
        StateChanged += (_, _) => ShowPendingUpdate();
        Activated += (_, _) => ShowPendingUpdate();
        ShowPendingUpdate();
    }

    private void ShowPendingUpdate()
    {
        if (_pendingUpdate is null || !IsVisible || WindowState == WindowState.Minimized) return;
        if (OwnedWindows.Cast<Window>().Any(w => w.IsVisible)) return;
        var release = _pendingUpdate;
        _pendingUpdate = null;
        _ = Dispatcher.BeginInvoke(new Action(() =>
        {
            string message = string.Format(Loc.T("update.msg"), release.Tag, "v" + UpdateChecker.Current.ToString(3));
            if (!ConfirmDialog.Show(this, Loc.T("update.title"), message, Loc.T("common.yes"), Loc.T("common.no"))) return;
            try { Process.Start(new ProcessStartInfo(release.Url) { UseShellExecute = true }); }
            catch { }
        }), System.Windows.Threading.DispatcherPriority.ApplicationIdle);
    }

    private System.Windows.Threading.DispatcherTimer? _indexProgressTimer;
    private Stopwatch? _indexProgressSw;

    private void StartIndexingProgress()
    {
        StopIndexingProgress();
        _indexProgressSw = Stopwatch.StartNew();
        _indexProgressTimer = new System.Windows.Threading.DispatcherTimer
        {
            Interval = TimeSpan.FromMilliseconds(200)
        };
        _indexProgressTimer.Tick += (_, _) => UpdateIndexingProgress();
        _indexProgressTimer.Start();
        UpdateIndexingProgress();
    }

    private void UpdateIndexingProgress()
    {
        if (_indexProgressSw is null) return;

        var parts = new List<string>();
        foreach (var slot in _multi.Slots)
        {
            var idx = slot.Index;
            parts.Add(idx is not null
                ? string.Format(Loc.T("status.driveDone"), slot.DriveLetter, idx.Count)
                : string.Format(Loc.T("status.driveWorking"), slot.DriveLetter));
        }

        StatusText.Text = string.Format(Loc.T("status.indexingProgress"),
            (int)_indexProgressSw.Elapsed.TotalSeconds,
            string.Join("  ·  ", parts));
    }

    private void StopIndexingProgress()
    {
        _indexProgressTimer?.Stop();
        _indexProgressTimer = null;
        _indexProgressSw = null;
    }

    private void BuildOneDrive(MultiDriveIndex.DriveSlot slot)
    {
        var sw = Stopwatch.StartNew();
        try
        {
            uint volSerial = IndexStore.GetVolumeSerial(slot.DriveLetter);

            var cached = IndexStore.TryLoad(slot.DriveLetter);
            if (cached is not null
                && cached.VolumeSerial == volSerial
                && volSerial != 0)
            {
                try
                {
                    var (newUsn, changes) = UsnCatchUp.Apply(
                        cached.Index, slot.DriveLetter, cached.JournalId, cached.LastUsn);

                    slot.Index = cached.Index;
                    slot.BuildMs = sw.ElapsedMilliseconds;
                    _cacheMeta[slot.DriveLetter] = (cached.JournalId, volSerial);
                    lock (_resumeUsn) _resumeUsn[slot.DriveLetter] = (cached.JournalId, newUsn);

                    if (slot.Index.Ngram is null)
                    {
                        slot.Index.BuildNgramIndex();
                    }

                    Debug.WriteLine($"[{slot.DriveLetter}] Loaded from cache, applied {changes} changes in {sw.ElapsedMilliseconds}ms");
                    return;
                }
                catch (Exception ex)
                {
                    Debug.WriteLine($"[{slot.DriveLetter}] Catch-up failed: {ex.Message} — rebuilding");
                    IndexStore.Delete(slot.DriveLetter);
                }
            }

            var (idx, journalId, startUsn) = HelperLink.Active
                ? HelperLink.BuildIndex(slot.DriveLetter)
                : RawMftReader.BuildIndexWithJournalInfo(slot.DriveLetter);
            idx.BuildNgramIndex();   
            slot.Index = idx;
            slot.BuildMs = sw.ElapsedMilliseconds;
            _cacheMeta[slot.DriveLetter] = (journalId, volSerial);
            lock (_resumeUsn) _resumeUsn[slot.DriveLetter] = (journalId, startUsn);
        }
        catch (UnauthorizedAccessException)
        {
            slot.Error = "관리자 권한 필요";
        }
        catch (Exception ex)
        {
            slot.Error = ex.Message;
        }
    }

    private void StartMonitorIfReady(MultiDriveIndex.DriveSlot slot, bool startRank = true)
    {
        if (startRank && slot.Index is { NameRankReady: false } rankTarget)
            rankTarget.StartNameRankBuild();

        if (slot.Index is null || slot.Monitor is not null) return;
        try
        {
            (ulong JournalId, long Usn) resume;
            lock (_resumeUsn)
                if (!_resumeUsn.Remove(slot.DriveLetter, out resume)) resume = default;
            var monitor = new UsnJournalMonitor(slot.Index, slot.DriveLetter, resume.Usn, resume.JournalId);
            monitor.IndexChanged += OnIndexChanged;
            monitor.MetadataChanged += OnMetadataChanged;
            monitor.Start();
            slot.Monitor = monitor;

            _watcher.RegisterVolumeHandle(slot.DriveLetter, monitor.VolumeHandle);
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"[{slot.DriveLetter}] USN monitor failed: {ex.Message}");
        }
    }

    private void StartMetadataPreloader(MultiDriveIndex.DriveSlot slot)
    {
        if (slot.Index is null) return;

        var preloader = new MetadataPreloader(slot.Index, slot.DriveLetter);
        _preloaders.Add(preloader);
        preloader.Start();
    }

    private async void OnDriveArrived(string driveLetter)
    {
        bool isIndexable = false;
        for (int attempt = 0; attempt < 8; attempt++)
        {
            var list = DriveDetector.GetIndexableDrives(_settings.IndexRemovableDrives);
            if (list.Contains(driveLetter, StringComparer.OrdinalIgnoreCase))
            {
                isIndexable = true;
                break;
            }
            await Task.Delay(500); 
        }
        if (!isIndexable)
        {
            Debug.WriteLine($"[Watcher] {driveLetter} arrived but not indexable (non-NTFS or never became ready)");
            return;
        }

        if (_multi.ContainsDrive(driveLetter))
        {
            Debug.WriteLine($"[Watcher] {driveLetter} already in index, skipping");
            return;
        }

        var slot = new MultiDriveIndex.DriveSlot { DriveLetter = driveLetter };
        _multi.AddSlot(slot);
        UpdateFooterSummary();   

        await Task.Run(() => BuildOneDrive(slot));

        StartMonitorIfReady(slot);
        StartMetadataPreloader(slot);

        UpdateFooterSummary();

        if (!string.IsNullOrEmpty(_lastSearchQuery))
            OnIndexChanged();
    }

    private void OnDriveRemoved(string driveLetter)
    {
        if (!_multi.ContainsDrive(driveLetter)) return;

        _watcher.UnregisterVolume(driveLetter); 
        _multi.RemoveDrive(driveLetter);
        UpdateFooterSummary();

        if (!string.IsNullOrEmpty(_lastSearchQuery))
            RunSearch(queryOverride: _lastSearchQuery);
    }

    private void OnDriveQueryRemove(string driveLetter)
    {
        _watcher.UnregisterVolume(driveLetter);

        if (!_multi.ContainsDrive(driveLetter)) return;

        for (int i = _preloaders.Count - 1; i >= 0; i--)
        {
            if (string.Equals(_preloaders[i].DriveLetter, driveLetter, StringComparison.OrdinalIgnoreCase))
            {
                _preloaders[i].Stop();
                _preloaders.RemoveAt(i);
            }
        }

        _multi.RemoveDrive(driveLetter);
        UpdateFooterSummary();

        if (!string.IsNullOrEmpty(_lastSearchQuery))
            RunSearch(queryOverride: _lastSearchQuery);
    }

    private void UpdateFooterSummary()
    {
        if (DateTime.UtcNow < _footerNoticeUntil) return; 

        var slots = _multi.Slots;
        if (slots.Count == 0)
        {
            FooterText.Text = Loc.T("status.indexing");
            return;
        }

        var parts = slots.Select(s =>
        {
            if (s.Error is not null) return $"{s.DriveLetter} ✕";
            if (s.Index is null) return $"{s.DriveLetter} …";
            return $"{s.DriveLetter} {s.Index.LiveCount:N0}";
        });

        var summary = string.Join(" + ", parts);
        var total = _multi.TotalEntryCount;
        FooterText.Text = $"{summary} = {Loc.T("status.total")} {total:N0}{Loc.T("status.items")}";
    }

    private void SearchBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        if (SearchPlaceholder != null)
            SearchPlaceholder.Visibility = string.IsNullOrEmpty(SearchBox.Text) ? Visibility.Visible : Visibility.Collapsed;

        if (ClearSearchButton != null)
            ClearSearchButton.Visibility = string.IsNullOrEmpty(SearchBox.Text) ? Visibility.Collapsed : Visibility.Visible;

        if (!string.IsNullOrEmpty(SearchBox.Text) && HistoryPopup.IsOpen)
            HistoryPopup.IsOpen = false;
    }

    private void DebounceTimer_Tick(object? sender, EventArgs e)
    {
        _debounceTimer.Stop();
        RunSearch();
    }

    private static readonly Dictionary<string, string> _filterGroups = new()
    {
        ["doc"]   = "*.pdf *.doc *.docx *.xls *.xlsx *.ppt *.pptx *.txt *.hwp *.hwpx",
        ["img"]   = "*.jpg *.jpeg *.png *.gif *.bmp *.webp *.svg *.ico *.tiff",
        ["media"] = "*.mp4 *.avi *.mkv *.mov *.wmv *.mp3 *.wav *.flac *.m4a",
        ["exe"]   = "*.exe *.msi *.bat *.cmd",
        ["zip"]   = "*.zip *.rar *.7z *.tar *.gz",
    };

    private void ApplyFilter(string key)
    {
        if (!_filterGroups.TryGetValue(key, out var pattern)) return;

        var keep = string.Join(" ",
            SearchBox.Text.Split(' ', StringSplitOptions.RemoveEmptyEntries)
                .Where(t => !t.StartsWith("*.") &&
                            !(t.StartsWith(".") && t.Length > 1 && !t.Contains('\\'))));

        SearchBox.Text = string.IsNullOrWhiteSpace(keep)
            ? pattern
            : $"{pattern} {keep}";

        SearchBox.CaretIndex = SearchBox.Text.Length;
        SearchBox.Focus();

        HistoryPopup.IsOpen = false;
        RunSearch();
    }

    private void ApplyKindFilter(string? token)
    {
        var kept = SplitQueryTokens(SearchBox.Text)
            .Where(t => !t.Equals("folder:", StringComparison.OrdinalIgnoreCase)
                     && !t.Equals("dir:", StringComparison.OrdinalIgnoreCase)
                     && !t.Equals("file:", StringComparison.OrdinalIgnoreCase))
            .ToList();

        for (int i = 0; i < kept.Count; i++)
            if (kept[i].Contains(' ')) kept[i] = "\"" + kept[i] + "\"";

        if (token != null) kept.Add(token);

        SearchBox.Text = string.Join(" ", kept);
        SearchBox.CaretIndex = SearchBox.Text.Length;
        SearchBox.Focus();
        HistoryPopup.IsOpen = false;
        RunSearch();
    }

    private void ApplyAttrFilter(bool isSize, string? token)
    {
        var kept = SplitQueryTokens(SearchBox.Text)
            .Where(t =>
            {
                if (t.Length < 2 || (t[0] != '>' && t[0] != '<')) return true;  
                bool tokenIsSize = char.ToUpperInvariant(t[^1]) == 'B';
                return tokenIsSize != isSize;                                   
            })
            .ToList();

        for (int i = 0; i < kept.Count; i++)
            if (kept[i].Contains(' ')) kept[i] = "\"" + kept[i] + "\"";

        if (token != null) kept.Add(token);

        SearchBox.Text = string.Join(" ", kept);
        SearchBox.CaretIndex = SearchBox.Text.Length;
        SearchBox.Focus();
        HistoryPopup.IsOpen = false;
        RunSearch();
    }

    private const int MaxHistory = 10;

    private bool _historyKeyboardNav;

    private void AddToHistory(string query)
    {
        query = query.Trim();
        if (string.IsNullOrWhiteSpace(query)) return;

        var h = _settings.SearchHistory;
        if (h.Count > 0 && string.Equals(h[0], query, StringComparison.Ordinal)) return;
        h.RemoveAll(x => string.Equals(x, query, StringComparison.OrdinalIgnoreCase));
        h.Insert(0, query);

        while (h.Count > MaxHistory)
            h.RemoveAt(h.Count - 1);

        _settings.Save();
    }

    private void ShowHistoryPopup()
    {
        if (!string.IsNullOrEmpty(SearchBox.Text))
        {
            HistoryPopup.IsOpen = false;
            return;
        }

        var pinned = _settings.PinnedSearches;
        var items = new List<HistoryItem>();
        foreach (var p in pinned)
            items.Add(new HistoryItem { Query = p, IsPinned = true });
        foreach (var q in _settings.SearchHistory)
            if (!pinned.Any(p => string.Equals(p, q, StringComparison.OrdinalIgnoreCase)))
                items.Add(new HistoryItem { Query = q });

        if (items.Count == 0)
        {
            HistoryPopup.IsOpen = false;
            return;
        }

        HistoryList.ItemsSource = null;
        HistoryList.ItemsSource = items;
        HistoryPopup.IsOpen = true;

        _ = Dispatcher.BeginInvoke(new Action(AttachHistoryScrollBarSizer),
                System.Windows.Threading.DispatcherPriority.Loaded);
    }

    private void RepositionHistoryPopup()
    {
        if (!HistoryPopup.IsOpen) return;
        double o = HistoryPopup.HorizontalOffset;
        HistoryPopup.HorizontalOffset = o + 0.1;
        HistoryPopup.HorizontalOffset = o;
        PinHistoryPopup();
        PinHistoryPopupAfterLayout();
    }

    private void PinHistoryPopupAfterLayout()
    {
        _ = Dispatcher.BeginInvoke(new Action(PinHistoryPopup),
                System.Windows.Threading.DispatcherPriority.Loaded);
    }

    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(IntPtr hWnd, IntPtr insertAfter, int x, int y, int cx, int cy, uint flags);

    private void PinHistoryPopup()
    {
        if (!HistoryPopup.IsOpen || HistoryPopup.Child is null) return;
        if (PresentationSource.FromVisual(HistoryPopup.Child) is not HwndSource src) return;

        var pt = SearchBox.PointToScreen(new System.Windows.Point(
            HistoryPopup.HorizontalOffset, SearchBox.ActualHeight + HistoryPopup.VerticalOffset));

        const uint SWP_NOSIZE = 0x0001, SWP_NOZORDER = 0x0004, SWP_NOACTIVATE = 0x0010;
        SetWindowPos(src.Handle, IntPtr.Zero, (int)Math.Round(pt.X), (int)Math.Round(pt.Y), 0, 0,
            SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    }

    private void ClearSearchButton_Click(object sender, RoutedEventArgs e)
    {
        HistoryPopup.IsOpen = false;
        _debounceTimer.Stop();
        ClearResultSelectionFast();
        SearchBox.Clear();
        RunSearch();
        SearchBox.Focus();
    }

    private void SearchButton_Click(object sender, RoutedEventArgs e)
    {
        HistoryPopup.IsOpen = false;
        _debounceTimer.Stop();
        RunSearch();
        SearchBox.Focus();
    }

    private void SearchBox_Click(object sender, RoutedEventArgs e)
    {
        ShowHistoryPopup();
    }

    private void HistoryList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_historyKeyboardNav)
        {
            _historyKeyboardNav = false;
            return;
        }

        if (HistoryList.SelectedItem is not HistoryItem picked) return;

        HistoryPopup.IsOpen = false;
        HistoryList.SelectedItem = null;

        SearchBox.Text = picked.Query;
        SearchBox.CaretIndex = SearchBox.Text.Length;
        SearchBox.Focus();

        RunSearch();
    }

    private void HistoryDelete_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button btn || btn.Tag is not HistoryItem item) return;

        _settings.PinnedSearches.RemoveAll(
            x => string.Equals(x, item.Query, StringComparison.OrdinalIgnoreCase));
        _settings.SearchHistory.RemoveAll(
            x => string.Equals(x, item.Query, StringComparison.OrdinalIgnoreCase));
        _settings.Save();

        ShowHistoryPopup();  

        e.Handled = true;  
    }

    private void HistoryPin_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button btn || btn.Tag is not HistoryItem item) return;

        var p = _settings.PinnedSearches;
        p.RemoveAll(x => string.Equals(x, item.Query, StringComparison.OrdinalIgnoreCase));
        if (!item.IsPinned)
            p.Add(item.Query);
        _settings.Save();

        ShowHistoryPopup();   

        e.Handled = true;
    }

    private async void RunSearch(bool isAuto = false, string? queryOverride = null)
    {
        var query = queryOverride ?? SearchBox.Text;

        if (!isAuto)
        {
            _footerNoticeTimer.Stop();
            _footerNoticeUntil = DateTime.MinValue;
            IsSelectAllMode = false;
        }

        foreach (var p in _preloaders) p.Pause();
        _preloadResumeTimer.Stop();   

        var indexes = _multi.GetActiveIndexes();

        // 폴더가 지워졌는데 그 안의 항목에 삭제 기록이 오지 않아 유령으로 남은 것을 정리한다.
        // 폴더 삭제가 있었을 때만 실제로 동작하므로 평소 검색에는 비용이 없다.
        lock (_multi)
        {
            foreach (var ix in indexes) ix.PurgeOrphansIfNeeded();
        }

        if (string.IsNullOrWhiteSpace(query) || indexes.Count == 0)
        {
            if (string.IsNullOrWhiteSpace(query)) _lastSearchQuery = "";
            _searchCts?.Cancel();
            ++_searchSequence;
            _resultsCapped = false;
            SetResultRows(null);
            EmptyHint.Visibility = Visibility.Collapsed;
            UpdateFooterSummary();
            return;
        }

        _searchCts?.Cancel();
        var cts = new CancellationTokenSource();
        _searchCts = cts;
        long mySeq = ++_searchSequence;

        try
        {
            var sw = Stopwatch.StartNew();

            var hits = await Task.Run(() =>
            {
                cts.Token.ThrowIfCancellationRequested();
                lock (_multi)
                {
                    return _engine.Search(indexes, query, maxResults: int.MaxValue);
                }
            }, cts.Token);

            if (mySeq != _searchSequence) return;

            var rows = new List<SearchResultRow>(hits.Count);
            foreach (var hit in hits)
            {
                cts.Token.ThrowIfCancellationRequested();
                rows.Add(new SearchResultRow
                {
                    SourceIndex = hit.Index,
                    EntryIndex = hit.EntryIndex,
                    Drive = hit.Index.DriveLetter,
                    Kind = hit.Index.IsDirectory(hit.EntryIndex) ? "폴더" : "파일"
                });
            }

            if (mySeq != _searchSequence) return;

            int sortVer = _sortVersion;
            var sortedRows = await Task.Run(() => SortRows(rows), cts.Token);

            if (mySeq != _searchSequence) return;

            while (sortVer != _sortVersion)
            {
                sortVer = _sortVersion;
                sortedRows = await Task.Run(() => SortRows(rows), cts.Token);
                if (mySeq != _searchSequence) return;
            }

            bool capped = sortedRows.Count > MaxDisplayResults;
            if (capped) sortedRows.RemoveRange(MaxDisplayResults, sortedRows.Count - MaxDisplayResults);
            _resultsCapped = capped;

            if (_recentlyDeletedEntries.Count > 0)
            {
                long now = Environment.TickCount64;
                foreach (var old in _recentlyDeletedEntries.Where(kv => now - kv.Value > RecentlyDeletedTtlMs)
                                                           .Select(kv => kv.Key).ToList())
                    _recentlyDeletedEntries.Remove(old);
            }

            if (_recentlyDeletedEntries.Count > 0)
            {
                sortedRows = sortedRows.Where(r =>
                {
                    var key = (r.SourceIndex, r.EntryIndex);
                    if (!_recentlyDeletedEntries.ContainsKey(key)) return true;
                    if (!RobustDelete.PathExists(r.Path)) return false;
                    _recentlyDeletedEntries.Remove(key);
                    return true;
                }).ToList();
            }

            if (_pendingRenames.Count > 0) ApplyPendingRenames(sortedRows);

            var prevSelected = new HashSet<(HdrTracer.Core.FileIndex, int)>();
            Dictionary<HdrTracer.Core.FileIndex, bool[]>? bigMarks = null;
            SearchResultRow? oldBigAnchor = null, oldBigEnd = null;
            (HdrTracer.Core.FileIndex, int)? wpfAnchorKey = null;
            if (isAuto || query == _lastSearchQuery)
            {
                if (_bigSel && _lastRows is not null)
                {
                    bigMarks = BuildPickedMarks(_lastRows);
                    oldBigAnchor = _bigAnchor;
                    oldBigEnd = _bigEnd;
                }
                else
                {
                    foreach (var r in ResultsList.SelectedItems.OfType<SearchResultRow>())
                        prevSelected.Add((r.SourceIndex, r.EntryIndex));
                    object? ai = LbAnchor?.GetValue(ResultsList);
                    if ((ai as SearchResultRow ?? ai?.GetType().GetProperty("Item", NpInst)?.GetValue(ai)) is SearchResultRow ar)
                        wpfAnchorKey = (ar.SourceIndex, ar.EntryIndex);
                }
            }
            else if (_bigSel)
            {
                _bigSel = false;
                _bigCount = 0;
                _bigAnchor = null;
                _bigEnd = null;
            }

            if (bigMarks is not null)
            {
                SearchResultRow? newAnchor = null, newEnd = null;
                HdrTracer.Core.FileIndex? markIx = null;
                bool[]? marks = null;
                foreach (var r in sortedRows)
                {
                    if (!ReferenceEquals(r.SourceIndex, markIx))
                    {
                        markIx = r.SourceIndex;
                        bigMarks.TryGetValue(markIx, out marks);
                    }
                    if (marks is not null && (uint)r.EntryIndex < (uint)marks.Length && marks[r.EntryIndex]) r.Picked = true;
                    if (oldBigAnchor is not null && ReferenceEquals(r.SourceIndex, oldBigAnchor.SourceIndex) && r.EntryIndex == oldBigAnchor.EntryIndex) newAnchor = r;
                    if (oldBigEnd is not null && ReferenceEquals(r.SourceIndex, oldBigEnd.SourceIndex) && r.EntryIndex == oldBigEnd.EntryIndex) newEnd = r;
                }
                _bigAnchor = newAnchor;
                _bigEnd = newEnd;
                _bigEndIndex = -1;
            }

            bool hadRowFocus = IsActive && Keyboard.FocusedElement is DependencyObject hfd
                && ItemsControl.ContainerFromElement(ResultsList, hfd) is ListViewItem;

            sw.Stop();
            SetResultRows(sortedRows);
            EmptyHint.Visibility = sortedRows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            _lastSearchQuery = query;

            if (prevSelected.Count > 0)
            {
                _restoringSelection = true;
                try
                {
                    ResultsList.SelectedItems.Clear();

                    var pick = new List<object>(prevSelected.Count);

                    foreach (var r in sortedRows)
                    {
                        if (!prevSelected.Contains((r.SourceIndex, r.EntryIndex))) continue;

                        pick.Add(r);
                        if (pick.Count == prevSelected.Count) break;
                    }

                    if (pick.Count > 0) RestoreResultSelection(pick);

                    if (wpfAnchorKey is { } ak)
                    {
                        SearchResultRow? anchorRow = null;
                        int anchorAt = 0;
                        foreach (var r in sortedRows)
                        {
                            if (ReferenceEquals(r.SourceIndex, ak.Item1) && r.EntryIndex == ak.Item2)
                            {
                                anchorRow = r;
                                break;
                            }
                            anchorAt++;
                        }
                        if (anchorRow is not null) SetWpfAnchor(anchorRow, anchorAt);
                    }
                }
                finally
                {
                    _restoringSelection = false;
                }
            }

            if (hadRowFocus)
                _ = Dispatcher.BeginInvoke(new Action(() => FocusTrackedRow(allowScroll: false)),
                        System.Windows.Threading.DispatcherPriority.Loaded);

            if (sortedRows.Count > 0 && !string.IsNullOrWhiteSpace(query))
                AddToHistory(query);

            _preloadResumeTimer.Stop();
            _preloadResumeTimer.Start();

            if (!isAuto)
                _lastSearchMs = sw.ElapsedMilliseconds;

            if (!_scrollBarSizerAttached)
            {
                _scrollBarSizerAttached = true;
                _ = Dispatcher.BeginInvoke(new Action(AttachScrollBarSizer),
                        System.Windows.Threading.DispatcherPriority.Loaded);
            }

            if (!isAuto || DateTime.UtcNow >= _footerNoticeUntil)
            {
                FooterText.Text = capped
                    ? $"{sortedRows.Count:N0}+ {Loc.T("status.results")} ({_lastSearchMs}ms)"
                    : $"{sortedRows.Count:N0} {Loc.T("status.results")} ({_lastSearchMs}ms)";
            }

            _footerBeforeSelection = null; 
            if (EffectiveSelectedCount > 0) UpdateSelectionSummary();
        }
        catch (OperationCanceledException)
        { }
    }

    private void RunPinnedSearch(int index)
    {
        var p = _settings.PinnedSearches;
        if (index < 0 || index >= p.Count) return; 

        SearchBox.Text = p[index];
        SearchBox.CaretIndex = SearchBox.Text.Length;
        HistoryPopup.IsOpen = false;
        RunSearch();
    }

    private void OnIndexChanged()
    {
        Dispatcher.BeginInvoke(() =>
        {
            _indexChangedDebounce.Stop();
            _indexChangedDebounce.Start();
        });
    }

    private void OnMetadataChanged()
    {
        Dispatcher.BeginInvoke(() =>
        {
            if (!_metaRefreshTimer.IsEnabled) _metaRefreshTimer.Start();
        });
    }

    private async void HeaderButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button btn || btn.Tag is not string tag) return;

        SortColumn newCol = tag switch
        {
            "Drive" => SortColumn.Drive,
            "Name"  => SortColumn.Name,
            "Path"  => SortColumn.Path,
            "Size"  => SortColumn.Size,
            "Date"  => SortColumn.Date,
            "Kind"  => SortColumn.Kind,
            _ => SortColumn.Name
        };

        bool sameColumnToggle = (newCol == _sortColumn); 

        if (sameColumnToggle)
        {
            _sortAscending = !_sortAscending;
        }
        else
        {
            _sortColumn = newCol;
            _sortAscending = true;
        }

        _sortVersion++;

        _settings.SortColumn = _sortColumn.ToString();
        _settings.SortAscending = _sortAscending;
        _settings.Save();

        if (_resultsCapped)
        {
            RunSearch(isAuto: true);
            return;
        }

        if (ResultsList.ItemsSource is List<SearchResultRow> currentRows)
        {
            if (sameColumnToggle)
            {
                var reversed = new List<SearchResultRow>(currentRows.Count);
                for (int i = currentRows.Count - 1; i >= 0; i--)
                    reversed.Add(currentRows[i]);
                SetResultRows(reversed);
            }
            else
            {
                System.Windows.Input.Mouse.OverrideCursor = System.Windows.Input.Cursors.Wait;
                try
                {
                    long seq = _searchSequence;
                    int ver = _sortVersion;
                    var sorted = await Task.Run(() => SortRows(currentRows));
                    if (seq == _searchSequence && ver == _sortVersion) SetResultRows(sorted);
                }
                finally
                {
                    System.Windows.Input.Mouse.OverrideCursor = null;
                }
            }
        }
    }

    private long _lastScrollTicks;

    private void ResultsList_ScrollChanged(object sender, ScrollChangedEventArgs e)
    {
        _lastScrollTicks = Environment.TickCount64;

        if (e.OriginalSource is not ScrollViewer sv) return;

        double w = sv.ComputedVerticalScrollBarVisibility == Visibility.Visible ? 11 : 0;
        var lastCol = HeaderGrid.ColumnDefinitions[^1];
        if (lastCol.Width.Value != w)
            lastCol.Width = new GridLength(w);
    }

    private const double MinColumnWidth = 30;

    private double _lastDragMouseX = -1;

    private static double MinWidthOf(string group) => group switch
    {
        "ColDrive" => 40,
        "ColName"  => 80,
        "ColPath"  => PathMinWidth,
        "ColSize"  => 60,
        "ColDate"  => 80,
        _          => 30,
    };
    private const double PathMinWidth = 60;

    private void ColumnSplitter_DragDelta(object sender, System.Windows.Controls.Primitives.DragDeltaEventArgs e)
    {
        if (sender is not System.Windows.Controls.Primitives.Thumb thumb) return;
        if (thumb.Tag is not string tag) return;

        double mouseX = System.Windows.Input.Mouse.GetPosition(HeaderGrid).X;
        if (_lastDragMouseX < 0)
        {
            _lastDragMouseX = mouseX;
            return;
        }
        double d = mouseX - _lastDragMouseX;
        _lastDragMouseX = mouseX;
        if (d == 0) return;

        NormalizeColumnWeights();

        switch (tag)
        {
            case "ColDrive":   AdjustTwoPixel("ColDrive", "ColName", d); break; 
            case "ColName":    AdjustTwoPixel("ColName", "ColPath", d); break; 
            case "ColSizeLeft":AdjustTwoPixel("ColPath", "ColSize", d); break; 
            case "ColSize":    AdjustTwoPixel("ColSize", "ColDate", d); break; 
        }
    }

    private void NormalizeColumnWeights()
    {
        Cols.SetDrive(HeaderActualWidth(0));
        Cols.SetName(HeaderActualWidth(1));
        Cols.SetPath(HeaderActualWidth(2));
        Cols.SetSize(HeaderActualWidth(3));
        Cols.SetDate(HeaderActualWidth(4));
    }

    private void ColumnSplitter_DragCompleted(object sender, System.Windows.Controls.Primitives.DragCompletedEventArgs e)
    {
        _lastDragMouseX = -1;
        SaveColumnWidths();
    }

    private void SaveColumnWidths()
    {
        _settings.ColWidthDrive = HeaderActualWidth(0);
        _settings.ColWidthName  = HeaderActualWidth(1);
        _settings.ColWidthPath  = HeaderActualWidth(2);
        _settings.ColWidthSize  = HeaderActualWidth(3);
        _settings.ColWidthDate  = HeaderActualWidth(4);
        _settings.Save();
    }

    private void ApplySavedColumnWidths()
    {
        bool allValid =
            _settings.ColWidthDrive >= MinWidthOf("ColDrive") &&
            _settings.ColWidthName  >= MinWidthOf("ColName")  &&
            _settings.ColWidthPath  >= MinWidthOf("ColPath")  &&
            _settings.ColWidthSize  >= MinWidthOf("ColSize")  &&
            _settings.ColWidthDate  >= MinWidthOf("ColDate");

        if (!allValid) return;   

        Cols.SetDrive(_settings.ColWidthDrive);
        Cols.SetName(_settings.ColWidthName);
        Cols.SetPath(_settings.ColWidthPath);
        Cols.SetSize(_settings.ColWidthSize);
        Cols.SetDate(_settings.ColWidthDate);
    }

    private void RestoreWindowPlacement()
    {
        var s = _settings;
        if (s.WinWidth < 100 || s.WinHeight < 100) return;

        Width  = Math.Max(MinWidth,  s.WinWidth);
        Height = Math.Max(MinHeight, s.WinHeight);

        double sx = 1.0, sy = 1.0;
        try
        {
            var ps = System.Windows.Forms.Screen.PrimaryScreen;
            if (ps is not null && SystemParameters.PrimaryScreenWidth > 0)
            {
                sx = ps.Bounds.Width  / SystemParameters.PrimaryScreenWidth;
                sy = ps.Bounds.Height / SystemParameters.PrimaryScreenHeight;
            }
        }
        catch { }

        var titleRect = new System.Drawing.Rectangle(
            (int)(s.WinLeft * sx), (int)(s.WinTop * sy),
            (int)(Width * sx), (int)(30 * sy));

        bool visible = false;
        try
        {
            foreach (var scr in System.Windows.Forms.Screen.AllScreens)
            {
                var inter = System.Drawing.Rectangle.Intersect(scr.WorkingArea, titleRect);
                if (inter.Width >= 50 && inter.Height >= 10) { visible = true; break; }
            }
        }
        catch { }

        if (visible)
        {
            WindowStartupLocation = WindowStartupLocation.Manual;
            Left = s.WinLeft;
            Top  = s.WinTop;
        }

        if (s.WinMaximized)
        {
            WindowState = WindowState.Maximized;
            Loaded += MaximizeClampOnLoaded;
        }
    }

    private void MaximizeClampOnLoaded(object sender, RoutedEventArgs e)
    {
        Loaded -= MaximizeClampOnLoaded;
        MainWindow_StateChanged(this, EventArgs.Empty);
    }

    private void ResetColumnWidths()
    {
        Cols.SetDrive(50);
        Cols.SetName(280);
        Cols.SetPath(300);
        Cols.SetSize(80);
        Cols.SetDate(120);

        _settings.ColWidthDrive = 50;
        _settings.ColWidthName  = 280;
        _settings.ColWidthPath  = 300;
        _settings.ColWidthSize  = 80;
        _settings.ColWidthDate  = 120;
        _settings.Save();
    }

    private double HeaderActualWidth(int index)
    {
        if (index < HeaderGrid.ColumnDefinitions.Count)
            return HeaderGrid.ColumnDefinitions[index].ActualWidth;
        return 0;
    }

    private double ColPx(string group) => group switch
    {
        "ColDrive" => Cols.DrivePx,
        "ColName"  => Cols.NamePx,
        "ColPath"  => Cols.PathPx,
        "ColSize"  => Cols.SizePx,
        "ColDate"  => Cols.DatePx,
        _ => 0,
    };
    private void SetCol(string group, double px)
    {
        switch (group)
        {
            case "ColDrive": Cols.SetDrive(px); break;
            case "ColName":  Cols.SetName(px);  break;
            case "ColPath":  Cols.SetPath(px); break;
            case "ColSize":  Cols.SetSize(px);  break;
            case "ColDate":  Cols.SetDate(px);  break;
        }
    }
    
    private static int HeaderIndexOf(string group) => group switch
    {
        "ColDrive" => 0,
        "ColName"  => 1,
        "ColPath"  => 2,
        "ColSize"  => 3,
        "ColDate"  => 4,
        _ => -1,
    };
    private double ColActual(string group)
    {
        int i = HeaderIndexOf(group);
        return i >= 0 ? HeaderActualWidth(i) : ColPx(group);
    }

    private void AdjustTwoPixel(string leftGroup, string rightGroup, double delta)
    {
        double lw = ColActual(leftGroup), rw = ColActual(rightGroup);
        double lMin = MinWidthOf(leftGroup), rMin = MinWidthOf(rightGroup);
        double want = delta;

        if (lw + delta < lMin) delta = lMin - lw;
        if (rw - delta < rMin) delta = rw - rMin;

        const double eps = 0.5;
        if (want > 0 && delta <= eps) return;
        if (want < 0 && delta >= -eps) return;

        SetCol(leftGroup,  lw + delta);
        SetCol(rightGroup, rw - delta);
    }

    public void BringToFront()
    {
        _ = Dispatcher.BeginInvoke(new Action(() =>
        {
            if (_trayIcon is not null)
            {
                _trayIcon.ShowWindow();   
            }
            else
            {
                if (Visibility != Visibility.Visible) Show();
                if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
                Activate();
                TrayIconHelper.ForceForeground(this);
                Topmost = true;
                Topmost = false;
                Focus();
            }
        }));
    }

    private static ulong NamePrefixKey(SearchResultRow r, int start)
        => HdrTracer.Core.NaturalName.Prefix(r.SourceIndex.GetNameSpan(r.EntryIndex), start);

    private static List<SearchResultRow> SortByName(List<SearchResultRow> rows)
    {
        var groups = new Dictionary<HdrTracer.Core.FileIndex, (List<SearchResultRow> Ranked, List<int> Keys, List<SearchResultRow> Unranked)>();
        var snapshots = new Dictionary<HdrTracer.Core.FileIndex, (int[] Ranks, int Count)>();

        foreach (var r in rows)
        {
            var ix = r.SourceIndex;
            if (!groups.TryGetValue(ix, out var g))
            {
                g = (new List<SearchResultRow>(), new List<int>(), new List<SearchResultRow>());
                groups[ix] = g;
                if (!ix.NameRankReady && ix.NameRankBuilding) ix.WaitNameRank(10_000);
                snapshots[ix] = ix.GetNameRankSnapshot();
            }

            var snap = snapshots[ix];
            int rank = (uint)r.EntryIndex < (uint)snap.Count ? snap.Ranks[r.EntryIndex] : -1;
            if (rank >= 0)
            {
                g.Ranked.Add(r);
                g.Keys.Add(rank);
            }
            else
            {
                g.Unranked.Add(r);
            }
        }

        var sorted = new List<List<SearchResultRow>>(groups.Count);
        foreach (var (ix, g) in groups)
        {
            var keys = g.Keys.ToArray();
            var items = g.Ranked.ToArray();
            Array.Sort(keys, items);
            var list = new List<SearchResultRow>(items);

            if (g.Unranked.Count > 0)
            {
                var extra = SortUnranked(g.Unranked);
                list = InsertSorted(list, extra);

                if (ix.UnrankedEstimate > 20_000)
                    _ = Task.Run(() => { try { ix.BuildNameRank(); } catch { } });
            }
            sorted.Add(list);
        }

        return sorted.Count == 1 ? sorted[0] : MergeSorted(sorted);
    }

    private static List<SearchResultRow> SortUnranked(List<SearchResultRow> rows)
    {
        if (rows.Count >= 50_000)
        {
            return rows.AsParallel()
                       .OrderBy(r => NamePrefixKey(r, 0))
                       .ThenBy(r => NamePrefixKey(r, 4))
                       .ThenBy(r => r, RowTieComparer.Instance)
                       .ToList();
        }
        var copy = new List<SearchResultRow>(rows);
        copy.Sort(RowTieComparer.Instance);
        return copy;
    }

    private static List<SearchResultRow> InsertSorted(List<SearchResultRow> baseList, List<SearchResultRow> extra)
    {
        if (extra.Count == 0) return baseList;
        if (baseList.Count == 0) return extra;

        var cmp = RowNameComparer.Instance;
        var result = new List<SearchResultRow>(baseList.Count + extra.Count);
        int b = 0;
        foreach (var x in extra)
        {
            int lo = b, hi = baseList.Count;
            while (lo < hi)
            {
                int mid = (lo + hi) >> 1;
                if (cmp.Compare(baseList[mid], x) <= 0) lo = mid + 1;
                else hi = mid;
            }
            while (b < lo) result.Add(baseList[b++]);
            result.Add(x);
        }
        while (b < baseList.Count) result.Add(baseList[b++]);
        return result;
    }

    private static List<SearchResultRow> MergeSorted(List<List<SearchResultRow>> lists)
    {
        var cmp = RowNameComparer.Instance;
        int total = 0;
        foreach (var l in lists) total += l.Count;

        var result = new List<SearchResultRow>(total);
        var pos = new int[lists.Count];
        while (result.Count < total)
        {
            int best = -1;
            for (int i = 0; i < lists.Count; i++)
            {
                if (pos[i] >= lists[i].Count) continue;
                if (best < 0 || cmp.Compare(lists[i][pos[i]], lists[best][pos[best]]) < 0) best = i;
            }
            result.Add(lists[best][pos[best]++]);
        }
        return result;
    }

    private sealed class RowTieComparer : IComparer<SearchResultRow>
    {
        public static readonly RowTieComparer Instance = new();

        public int Compare(SearchResultRow? a, SearchResultRow? b)
        {
            int c = RowNameComparer.Instance.Compare(a, b);
            if (c != 0 || a is null || b is null) return c;
            c = string.CompareOrdinal(a.Drive, b.Drive);
            return c != 0 ? c : a.EntryIndex.CompareTo(b.EntryIndex);
        }
    }

    private sealed class RowNameComparer : IComparer<SearchResultRow>
    {
        public static readonly RowNameComparer Instance = new();

        public int Compare(SearchResultRow? a, SearchResultRow? b)
        {
            if (ReferenceEquals(a, b)) return 0;
            if (a is null) return -1;
            if (b is null) return 1;
            return HdrTracer.Core.NaturalName.Compare(
                a.SourceIndex.GetNameSpan(a.EntryIndex), b.SourceIndex.GetNameSpan(b.EntryIndex));
        }
    }

    private static List<SearchResultRow> SortByKeyThenName<TKey>(List<SearchResultRow> rows, Func<SearchResultRow, TKey> key, bool ascending) where TKey : IComparable<TKey>
    {
        int n = rows.Count;
        var keys = new TKey[n];
        var perm = new int[n];
        var ranks = new int[n];
        HdrTracer.Core.FileIndex? lastIx = null;
        int[] snapRanks = Array.Empty<int>();
        int snapCount = 0;
        for (int i = 0; i < n; i++)
        {
            var r = rows[i];
            keys[i] = key(r);
            perm[i] = i;
            if (!ReferenceEquals(r.SourceIndex, lastIx))
            {
                lastIx = r.SourceIndex;
                (snapRanks, snapCount) = lastIx.GetNameRankSnapshot();
            }
            ranks[i] = (uint)r.EntryIndex < (uint)snapCount ? snapRanks[r.EntryIndex] : -1;
        }
        Array.Sort(keys, perm);
        if (!ascending)
        {
            Array.Reverse(keys);
            Array.Reverse(perm);
        }
        var runs = new List<(int Start, int Length)>();
        for (int i = 0; i < n;)
        {
            int j = i + 1;
            while (j < n && keys[j].CompareTo(keys[i]) == 0) j++;
            if (j - i > 1) runs.Add((i, j - i));
            i = j;
        }
        var cmp = new RankTieComparer(rows, ranks);
        Parallel.ForEach(runs, run => Array.Sort(perm, run.Start, run.Length, cmp));
        var result = new List<SearchResultRow>(n);
        for (int i = 0; i < n; i++) result.Add(rows[perm[i]]);
        return result;
    }

    private sealed class RankTieComparer : IComparer<int>
    {
        private readonly List<SearchResultRow> _rows;
        private readonly int[] _ranks;

        public RankTieComparer(List<SearchResultRow> rows, int[] ranks)
        {
            _rows = rows;
            _ranks = ranks;
        }

        public int Compare(int x, int y)
        {
            var a = _rows[x];
            var b = _rows[y];
            int ra = _ranks[x], rb = _ranks[y];
            if (ra >= 0 && rb >= 0 && ReferenceEquals(a.SourceIndex, b.SourceIndex)) return ra.CompareTo(rb);
            return RowTieComparer.Instance.Compare(a, b);
        }
    }

    private List<SearchResultRow> SortRows(List<SearchResultRow> rows)
    {
        if (rows.Count == 0) return rows;

        if (_sortColumn == SortColumn.Size)
        {
            if (rows.Count >= 50_000)
                return SortByKeyThenName(rows, r => r.SortSize, _sortAscending);
            var copy = new List<SearchResultRow>(rows);
            var tie = RowTieComparer.Instance;
            if (_sortAscending) copy.Sort((a, b) => { int c = a.SortSize.CompareTo(b.SortSize); return c != 0 ? c : tie.Compare(a, b); });
            else copy.Sort((a, b) => { int c = b.SortSize.CompareTo(a.SortSize); return c != 0 ? c : tie.Compare(a, b); });
            return copy;
        }
        if (_sortColumn == SortColumn.Date)
            return SortByKeyThenName(rows, r => r.SortModified, _sortAscending);

        if (_sortColumn == SortColumn.Name)
        {
            if (rows.Count >= 50_000)
            {
                var byName = SortByName(rows);
                if (!_sortAscending) byName.Reverse();
                return byName;
            }
            var nameCopy = new List<SearchResultRow>(rows);
            if (_sortAscending) nameCopy.Sort(RowTieComparer.Instance);
            else nameCopy.Sort((a, b) => RowTieComparer.Instance.Compare(b, a));
            return nameCopy;
        }

        Func<SearchResultRow, string> keySelector = _sortColumn switch
        {
            SortColumn.Drive => r => r.Drive,
            SortColumn.Name  => r => r.Name,
            SortColumn.Path  => r => r.Path,
            SortColumn.Kind  => r => r.Kind,
            _ => r => r.Name
        };

        var comparer = _sortColumn == SortColumn.Path
            ? StringComparer.Ordinal
            : StringComparer.OrdinalIgnoreCase;

        if (rows.Count >= 50_000)
        {
            var ordered = _sortAscending
                ? rows.AsParallel().OrderBy(keySelector, comparer)
                : rows.AsParallel().OrderByDescending(keySelector, comparer);
            return ordered.ThenBy(r => r, RowTieComparer.Instance).ToList();
        }
        else
        {
            var copy = new List<SearchResultRow>(rows);
            var tie = RowTieComparer.Instance;
            if (_sortAscending) copy.Sort((a, b) => { int c = comparer.Compare(keySelector(a), keySelector(b)); return c != 0 ? c : tie.Compare(a, b); });
            else copy.Sort((a, b) => { int c = comparer.Compare(keySelector(b), keySelector(a)); return c != 0 ? c : tie.Compare(a, b); });
            return copy;
        }
    }

    private void FocusSearchCommand_Executed(object sender, ExecutedRoutedEventArgs e)
    {
        SearchBox.Focus();
        SearchBox.SelectAll();
    }

    private void ClearAndFocusCommand_Executed(object sender, ExecutedRoutedEventArgs e)
    {
        if (EffectiveSelectedCount > 0)
        {
            ExitSelectAllMode(refreshSummary: false);
            ClearResultSelectionFast();
            return;
        }

        SearchBox.Clear();
        SearchBox.Focus();
    }

    private void OpenCommand_Executed(object sender, ExecutedRoutedEventArgs e)
    {
        OpenSelected();
    }

    private void PropertiesCommand_Executed(object sender, ExecutedRoutedEventArgs e)
    {
        var row = GetSelectedRow();
        if (row is null) return;
        try { ShowFileProperties(row.Path); }
        catch (Exception ex) { ShowFooterNotice(string.Format(Loc.T("err.props"), ex.Message)); }
    }

    private void CopyFileCommand_Executed(object sender, ExecutedRoutedEventArgs e)
    {
        MenuCopyFile_Click(sender, e);
    }

    private void CopyPathCommand_Executed(object sender, ExecutedRoutedEventArgs e)
        => MenuCopyPath_Click(sender, e);

    private void SearchBox_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            if (HistoryPopup.IsOpen)
            {
                HistoryPopup.IsOpen = false;
            }
            else if (!string.IsNullOrEmpty(SearchBox.Text))
            {
                ClearResultSelectionFast();   
                SearchBox.Clear();
                RunSearch();          
            }
            else
            {
                _trayIcon?.HideWindow();
            }
            e.Handled = true;
            return;
        }

        if (HistoryPopup.IsOpen && HistoryList.Items.Count > 0 &&
            (e.Key == Key.Down || e.Key == Key.Up))
        {
            if (e.Key == Key.Down)
            {
                int next = HistoryList.SelectedIndex < 0
                    ? 0
                    : Math.Min(HistoryList.SelectedIndex + 1, HistoryList.Items.Count - 1);
                _historyKeyboardNav = true;
                HistoryList.SelectedIndex = next;
                if (HistoryList.SelectedItem is not null)
                    HistoryList.ScrollIntoView(HistoryList.SelectedItem);
            }
            else 
            {
                if (HistoryList.SelectedIndex <= 0)
                {
                    _historyKeyboardNav = true;
                    HistoryList.SelectedIndex = -1;
                }
                else
                {
                    _historyKeyboardNav = true;
                    HistoryList.SelectedIndex--;
                    if (HistoryList.SelectedItem is not null)
                        HistoryList.ScrollIntoView(HistoryList.SelectedItem);
                }
            }
            e.Handled = true;
            return;
        }

        if (e.Key == Key.Enter)
        {
            if (HistoryPopup.IsOpen && HistoryList.SelectedItem is HistoryItem highlighted)
            {
                SearchBox.Text = highlighted.Query;
                SearchBox.CaretIndex = SearchBox.Text.Length;
            }
            HistoryPopup.IsOpen = false;
            RunSearch();
            e.Handled = true;
            return;
        }

        if (e.Key != Key.Down) return;
        if (ResultsList.Items.Count == 0) return;

        e.Handled = true;

        if (_bigSel && _lastRows is { } bigRows)
        {
            int first = bigRows.FindIndex(r => r.Picked);
            Dispatcher.BeginInvoke(new Action(() => FocusRowKeepSelection(first)),
                System.Windows.Threading.DispatcherPriority.Background);
            return;
        }

        if (ResultsList.SelectedIndex < 0)
            ResultsList.SelectedIndex = 0;

        ResultsList.ScrollIntoView(ResultsList.SelectedItem);

        Dispatcher.BeginInvoke(new Action(() =>
        {
            ResultsList.UpdateLayout();
            if (ResultsList.ItemContainerGenerator.ContainerFromIndex(ResultsList.SelectedIndex)
                is ListViewItem item)
            {
                item.Focus();
                Keyboard.Focus(item);
            }
        }), System.Windows.Threading.DispatcherPriority.Background);
    }

        private void ResultsList_PreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        // 스크롤바를 누른 것은 선택을 바꾸려는 조작이 아니다.
        // IsClickOnEmptySpace가 스크롤바를 "빈 공간"으로 판정해 선택을 지우므로,
        // 여기서 먼저 걸러내지 않으면 스크롤만 해도 선택이 풀린다(건수와 무관).
        //
        // _dragArmed를 반드시 꺼야 한다. 항목을 클릭하면 이 값이 켜진 채로 남는데,
        // 그 상태로 스크롤바를 끌면 MouseMove가 드래그 앤 드롭을 시작한다.
        // DoDragDrop은 자체 루프를 도는 모달 동작이라 앱이 멈춘 것처럼 보이고,
        // 대상 경로를 모으느라 선택 항목 전부의 존재 여부를 디스크에서 확인한다.
        _pendingFocusRow = -1;

        if (IsClickOnScrollBar(e))
        {
            _dragArmed = false;
            return;
        }

        if (HandleBigSelectionClick(e)) return;

        _bulkClearOnUp = false;
        if ((Keyboard.Modifiers & (ModifierKeys.Control | ModifierKeys.Shift)) == 0
            && !IsClickOnEmptySpace(e)
            && (IsSelectAllMode || _bigSel || ResultsList.SelectedItems.Count > 2000 || IsPressOnSelectedOfMany(e)))
        {
            _bulkClearOnUp = true;
            _dragStart = e.GetPosition(null);
            _dragArmed = true;
            e.Handled = true;
            return;
        }

        ExitSelectAllMode(refreshSummary: false);

        bool bulk = ResultsList.SelectedItems.Count > 2000;

        if (IsClickOnEmptySpace(e))
        {
            ClearResultSelectionFast();
            _dragArmed = false;

            if (!ResultsList.IsKeyboardFocusWithin) ResultsList.Focus();

            if (bulk)
            {
                e.Handled = true;
                return;
            }
        }
        else
        {
            bool plainClick = (Keyboard.Modifiers & (ModifierKeys.Control | ModifierKeys.Shift)) == 0;
            if (plainClick && bulk)
            {
                ClearResultSelectionFast();

                e.Handled = true;
                return;
            }

            _dragStart = e.GetPosition(null);
            _dragArmed = true;
        }
    }

    /// <summary>
    /// 끌어 놓기의 기본 동작을 복사로 알린다.
    /// 이 값이 없으면 Windows 규칙대로 같은 드라이브 안에서는 이동이 되어 원본이 사라진다.
    /// 값 5 = DROPEFFECT_COPY.
    /// </summary>
    private bool _bulkClearOnUp;

    private bool IsPressOnSelectedOfMany(MouseButtonEventArgs e)
        => ResultsList.SelectedItems.Count > 1
           && e.OriginalSource is DependencyObject src
           && ItemsControl.ContainerFromElement(ResultsList, src) is ListViewItem { IsSelected: true };

    private void ResultsList_PreviewMouseLeftButtonUp(object sender, MouseButtonEventArgs e)
    {
        if (!_bulkClearOnUp) return;
        _bulkClearOnUp = false;
        _dragArmed = false;
        ExitSelectAllMode(refreshSummary: false);
        ClearResultSelectionFast();
        if (e.OriginalSource is DependencyObject src
            && ItemsControl.ContainerFromElement(ResultsList, src) is ListViewItem item)
        {
            ResultsList.SelectedItem = item.DataContext;
            SetWpfAnchor(item.DataContext, ResultsList.ItemContainerGenerator.IndexFromContainer(item));
            item.Focus();
        }
        else
        {
            UpdateSelectionSummary();
        }
        e.Handled = true;
    }

    private static void SetPreferredDropEffectCopy(System.Windows.DataObject data)
    {
        try
        {
            var ms = new System.IO.MemoryStream(4);
            ms.Write(BitConverter.GetBytes(5), 0, 4);
            ms.Position = 0;
            data.SetData("Preferred DropEffect", ms);
        }
        catch { }
    }

    private async void ResultsList_MouseMove(object sender, System.Windows.Input.MouseEventArgs e)
    {
        // 스크롤바 위에서는 드래그를 시작하지 않는다 (이중 안전장치)
        if (IsOverScrollBar(e.OriginalSource as DependencyObject))
        {
            _dragArmed = false;
            return;
        }

        if (!_dragArmed || e.LeftButton != MouseButtonState.Pressed) return;

        var pos = e.GetPosition(null);
        if (Math.Abs(pos.X - _dragStart.X) < SystemParameters.MinimumHorizontalDragDistance &&
            Math.Abs(pos.Y - _dragStart.Y) < SystemParameters.MinimumVerticalDragDistance)
            return;  

        _dragArmed = false;
        _bulkClearOnUp = false;

        var rows = GetSelectedRows();
        if (rows.Count == 0) return;

        var all = new List<string>(rows.Count);
        foreach (var r in rows)
            if (r.Path.Length > 0) all.Add(r.Path);

        bool[] readable;
        var start = _dragStart;
        bool waited = false;
        System.Windows.Input.Mouse.OverrideCursor = System.Windows.Input.Cursors.Wait;
        try
        {
            if (all.Count > 1)
            {
                var check = Task.Run(() => LimitedUserAccess.CanRead(all));
                waited = !check.Wait(300);
                readable = await check;
            }
            else
            {
                readable = LimitedUserAccess.CanRead(all);
            }
        }
        finally { System.Windows.Input.Mouse.OverrideCursor = null; }

        if (waited && (_dragStart != start || System.Windows.Input.Mouse.LeftButton != MouseButtonState.Pressed))
        {
            ShowFooterNotice(Loc.T("drag.ready"));
            return;
        }

        var paths = new List<string>(all.Count);
        for (int i = 0; i < all.Count; i++)
            if (readable[i]) paths.Add(all[i]);

        int denied = all.Count - paths.Count;
        if (denied > 0) ShowFooterNotice(string.Format(Loc.T("drag.noAccess"), denied));
        if (paths.Count == 0) return;

        var data = new System.Windows.DataObject(System.Windows.DataFormats.FileDrop, paths.ToArray());
        SetPreferredDropEffectCopy(data);

        try
        {
            // 허용 효과에서 Move를 빼면 탐색기가 드롭 자체를 거부한다.
            // 둘 다 허용하되, 위의 Preferred DropEffect로 복사를 선호한다고 알린다.
            System.Windows.DragDrop.DoDragDrop(ResultsList, data,
                System.Windows.DragDropEffects.Copy | System.Windows.DragDropEffects.Move);
        }
        catch { }
    }

    private string? _footerBeforeSelection;

    private DateTime _footerNoticeUntil = DateTime.MinValue;

    private const int SelectAllThreshold = 2000;

    public static readonly DependencyProperty IsSelectAllModeProperty =
        DependencyProperty.Register(nameof(IsSelectAllMode), typeof(bool), typeof(MainWindow),
            new PropertyMetadata(false,
                (d, e) => ((MainWindow)d).ApplySelectAllHighlight((bool)e.NewValue)));

    private static readonly System.Windows.Media.SolidColorBrush SelectAllBrush = MakeFrozen(0x09, 0x47, 0x71);
    private static readonly System.Windows.Media.SolidColorBrush RowNormalBrush = MakeFrozen(0, 0, 0, 0);
    private static readonly System.Windows.Media.SolidColorBrush RowHoverBrush = MakeFrozen(0x2D, 0x2D, 0x30);

    private static System.Windows.Media.SolidColorBrush MakeFrozen(byte r, byte g, byte b, byte a = 255)
    {
        var br = new System.Windows.Media.SolidColorBrush(
            System.Windows.Media.Color.FromArgb(a, r, g, b));
        br.Freeze();
        return br;
    }

    /// <summary>
    /// 전체 선택 강조. 행마다 트리거를 걸지 않고 리소스 하나만 바꾼다.
    /// 컨테이너마다 변경 알림을 구독하면 스크롤바를 빠르게 끌 때 구독·해지 비용이 커진다.
    /// </summary>
    private void ApplySelectAllHighlight(bool on)
    {
        if (ResultsList is null) return;

        ResultsList.Resources["RowBaseBrush"] = on ? SelectAllBrush : RowNormalBrush;

        // 전체 선택 중에는 마우스를 올려도 색이 바뀌지 않게 한다.
        // 그 행만 회색으로 변하면 거기만 선택이 풀린 것처럼 보인다.
        ResultsList.Resources["RowHoverBrush"] = on ? SelectAllBrush : RowHoverBrush;
    }

    public bool IsSelectAllMode
    {
        get => (bool)GetValue(IsSelectAllModeProperty);
        set => SetValue(IsSelectAllModeProperty, value);
    }

    /// <summary>하단 알림을 유지할 시간(초). 이 동안 선택 요약·총계가 덮어쓰지 못한다.</summary>
    private const double FooterNoticeSeconds = 8;

    /// <summary>알림 보호가 끝나면 원래 표시(총계 또는 선택 요약)로 되돌리는 타이머.</summary>
    private readonly System.Windows.Threading.DispatcherTimer _footerNoticeTimer = new();

    private void ShowFooterNotice(string text)
    {
        FooterText.Text = text;
        _footerBeforeSelection = null;

        // 알림을 보호할 시간. 이 동안에는 선택 요약도 총계도 덮어쓰지 못한다.
        // 무기한(MaxValue)으로 두면 알림이 영원히 남아 총계 표시로 돌아오지 못한다.
        _footerNoticeUntil = DateTime.UtcNow.AddSeconds(FooterNoticeSeconds);

        // 보호가 끝나면 스스로 원래 표시로 돌아간다.
        // (그때까지 아무 조작이 없으면 알림이 계속 남아 있게 되므로)
        _footerNoticeTimer.Stop();
        _footerNoticeTimer.Interval = TimeSpan.FromSeconds(FooterNoticeSeconds + 0.2);
        _footerNoticeTimer.Start();
    }

    private bool _historySizerAttached;

    private void AttachHistoryScrollBarSizer()
    {
        if (_historySizerAttached) return;
        try
        {
            HistoryList.ApplyTemplate();
            var sv = FindVisualChild<ScrollViewer>(HistoryList);
            if (sv is null) return;
            sv.ApplyTemplate();
            if (sv.Template.FindName("PART_VerticalScrollBar", sv) is System.Windows.Controls.Primitives.ScrollBar vbar)
            {
                ScrollBarThumbSizer.Attach(vbar, sv);
                _historySizerAttached = true;
            }
        }
        catch { }
    }

    private void AttachScrollBarSizer()
    {
        try
        {
            var sv = GetResultsScrollViewer();
            if (sv is null) return;
            sv.ApplyTemplate();
            if (sv.Template.FindName("PART_VerticalScrollBar", sv) is System.Windows.Controls.Primitives.ScrollBar vbar)
                ScrollBarThumbSizer.Attach(vbar, sv);
        }
        catch { }
    }

    private ScrollViewer? GetResultsScrollViewer()
    {
        try
        {
            if (System.Windows.Media.VisualTreeHelper.GetChildrenCount(ResultsList) == 0) return null;
            var deco = System.Windows.Media.VisualTreeHelper.GetChild(ResultsList, 0) as Decorator;
            return deco?.Child as ScrollViewer;
        }
        catch { return null; }
    }

    private void SetResultRows(List<SearchResultRow>? rows)
    {
        bool many = ResultsList.SelectedItems.Count > 2000;

        // 목록이 비면 전체 선택도 의미가 없다. 반대로 내용이 바뀌었을 뿐이면
        // (자동 재검색·정렬) 전체 선택은 그대로 둔다. 여기서 풀면
        // 배경에서 파일이 바뀔 때마다 사용자의 전체 선택이 저절로 사라진다.
        if (rows is null || rows.Count == 0) IsSelectAllMode = false;

        _lastRows = rows;

        if (_bigSel)
        {
            int c = 0;
            if (rows is not null)
                foreach (var r in rows)
                    if (r.Picked) c++;
            _bigCount = c;
            if (c == 0)
            {
                _bigSel = false;
                _bigAnchor = null;
                _bigEnd = null;
            }
        }

        _selectionSummaryTimer?.Stop();
        _suppressSelectionSummary = true;
        try
        {
            if (many) ResultsList.ItemsSource = null;
            ResultsList.ItemsSource = rows;
        }
        finally
        {
            _suppressSelectionSummary = false;
        }

        UpdateSelectionSummary();
    }

        private void ClearResultSelectionFast()
    {

        if (System.Windows.Input.Mouse.Captured is not null)
            System.Windows.Input.Mouse.Capture(null);

        if (_bigSel) ExitBigSelection();

        if (ResultsList.SelectedItems.Count == 0)
        {
            UpdateSelectionSummary();
            return;
        }

        int n = ResultsList.SelectedItems.Count;

        _selectionSummaryTimer?.Stop();
        _suppressSelectionSummary = true;

        try
        {
            if (n > 2000 && ResultsList.ItemsSource is List<SearchResultRow> rows)
            {
                var sv = GetResultsScrollViewer();
                double offset = sv?.VerticalOffset ?? 0;

                ResultsList.ItemsSource = null;
                ResultsList.ItemsSource = rows;

                if (sv is not null && offset > 0)
                    _ = Dispatcher.BeginInvoke(new Action(() => sv.ScrollToVerticalOffset(offset)),
                            System.Windows.Threading.DispatcherPriority.Loaded);
            }
            else
            {
                ResultsList.UnselectAll();
            }
        }
        finally
        {
            _suppressSelectionSummary = false;
        }

        UpdateSelectionSummary();

        _runawayCount = 0;
    }

    private bool _suppressSelectionSummary;

    private bool _restoringSelection;

    private const int SelectionSummarySizeLimit = 20_000;

    private System.Windows.Threading.DispatcherTimer? _selectionSummaryTimer;

    private void ResultsList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        // 우리가 선택을 복원하는 중이면 한 개씩 늘어나는 것이 정상이다.
        // 이것을 폭주로 오인해 끊으면 사용자의 선택이 통째로 사라진다.
        if (_restoringSelection || _focusingKeepBig) return;

        if (_bigSel && e.AddedItems.Count > 0) ExitBigSelection(refreshSummary: false);

        if (e.AddedItems.Count == 1 && e.RemovedItems.Count == 0)
        {
            if (_runawayCount == 0) _runawayStart = DateTime.UtcNow;
            _runawayCount++;

            if (_runawayCount > 60 && (DateTime.UtcNow - _runawayStart).TotalSeconds < 3)
            {
                _runawayCount = 0;

                if (System.Windows.Input.Mouse.Captured is not null)
                    System.Windows.Input.Mouse.Capture(null);

                ResultsList.ItemsSource = null;
                ResultsList.ItemsSource = _lastRows;
                return;
            }
        }
        else
        {
            _runawayCount = 0;
        }

        if (_suppressSelectionSummary) return;

        if (_selectionSummaryTimer is null)
        {
            _selectionSummaryTimer = new System.Windows.Threading.DispatcherTimer
            {
                Interval = TimeSpan.FromMilliseconds(120)
            };
            _selectionSummaryTimer.Tick += (_, _) =>
            {
                _selectionSummaryTimer!.Stop();
                UpdateSelectionSummary();
            };
        }

        _selectionSummaryTimer.Stop();
        _selectionSummaryTimer.Start();
    }

    private void UpdateSelectionSummary()
    {
        // 알림(삭제 결과 등)이 떠 있는 동안에는 덮어쓰지 않는다.
        // 삭제 직후 목록이 갈아끼워지면서 SelectionChanged가 곧바로 발생하는데,
        // 여기서 선택 요약을 쓰면 알림이 눈에 보이기도 전에 사라진다.
        if (DateTime.UtcNow < _footerNoticeUntil) return;

        int n = EffectiveSelectedCount;
        if (n == 0)
        {
            if (_footerBeforeSelection != null)
            {
                FooterText.Text = _footerBeforeSelection;
                _footerBeforeSelection = null;
            }
            return;
        }

        _footerBeforeSelection ??= FooterText.Text;

        // 크기 합계는 항목 수가 많으면 생략한다.
        // SizeBytes는 아직 크기를 읽지 않은 행에서 파일 정보를 가져오므로,
        // 18만 건을 더하면 한 번에 800ms가 넘고 힙이 50MB씩 늘어난다.
        // 요약이 반복 호출되면 그 할당이 쌓여 Gen2 수집을 부르고 UI가 수 초간 멈춘다.
        if (n > SelectionSummarySizeLimit)
        {
            FooterText.Text = string.Format(Loc.T("status.selectedMany"), n);
            return;
        }

        long total = 0;

        // 전체 선택 모드에서는 SelectedItems가 비어 있다. 그것을 훑으면 합계가 0이 되어
        // 각 행에는 크기가 보이는데 합계만 0 B로 나오는 모순이 생긴다.
        if (IsSelectAllMode && _lastRows is not null)
        {
            foreach (var r in _lastRows) total += r.SizeBytes;
        }
        else if (_bigSel && _lastRows is not null)
        {
            foreach (var r in _lastRows)
                if (r.Picked) total += r.SizeBytes;
        }
        else
        {
            foreach (var it in ResultsList.SelectedItems)
                if (it is SearchResultRow r) total += r.SizeBytes;
        }

        FooterText.Text = string.Format(Loc.T("status.selected"),
            n, HdrTracer.Core.FileInfoFetcher.FormatSize(total));
    }

    private void ResultsList_ContextMenuOpening(object sender, ContextMenuEventArgs e)
    {
        var pos = Mouse.GetPosition(ResultsList);
        var hit = ResultsList.InputHitTest(pos) as DependencyObject;
        bool onScrollBar = IsOverScrollBar(hit);
        while (hit != null && hit is not ListViewItem)
        {
            if (hit == ResultsList) break;
            hit = System.Windows.Media.VisualTreeHelper.GetParent(hit);
        }
        if (hit is not ListViewItem && (onScrollBar || EffectiveSelectedCount == 0))
        {
            e.Handled = true;
        }
    }

    private static bool IsClickOnScrollBar(MouseButtonEventArgs e)
        => IsOverScrollBar(e.OriginalSource as DependencyObject);

    private static bool IsOverScrollBar(DependencyObject? dep)
    {
        for (int guard = 0; dep is not null && guard < 100; guard++)
        {
            if (dep is System.Windows.Controls.Primitives.ScrollBar) return true;
            dep = System.Windows.Media.VisualTreeHelper.GetParent(dep);
        }
        return false;
    }

    private bool IsClickOnEmptySpace(MouseButtonEventArgs e)
    {
        var dep = e.OriginalSource as DependencyObject;
        while (dep != null && dep is not ListViewItem)
        {
            if (dep == ResultsList) return true;
            dep = System.Windows.Media.VisualTreeHelper.GetParent(dep);
        }
        return dep is not ListViewItem;
    }

    private void ResultsList_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.A && (Keyboard.Modifiers & ModifierKeys.Control) != 0)
        {
            if (_lastRows is not null && _lastRows.Count > SelectAllThreshold)
            {
                EnterSelectAllMode();
                e.Handled = true;
                return;
            }
        }

        if (HandleBigSelectionKey(e))
        {
            e.Handled = true;
            return;
        }

        if (e.Key == Key.Escape)
        {
            ExitSelectAllMode(refreshSummary: false);
            ClearResultSelectionFast();
            SearchBox.Focus();
            e.Handled = true;
            return;
        }

        if (e.Key == Key.Delete
            && (Keyboard.Modifiers & ModifierKeys.Control) == 0
            && (Keyboard.Modifiers & ModifierKeys.Shift) == 0)
        {
            if (EffectiveSelectedCount > 0)
            {
                MenuDelete_Click(sender, e);
                e.Handled = true;
            }
            return;
        }

        if (e.Key == Key.F2)
        {
            if (ResultsList.SelectedItems.Count > 0)
            {
                MenuRename_Click(sender, e);
                e.Handled = true;
            }
            return;
        }

        if (e.Key == Key.N
            && (Keyboard.Modifiers & ModifierKeys.Control) == ModifierKeys.Control
            && (Keyboard.Modifiers & ModifierKeys.Shift) == ModifierKeys.Shift)
        {
            MenuCopyName_Click(sender, e);
            e.Handled = true;
            return;
        }

        if (e.Key == Key.Up || e.Key == Key.Down)
        {
            if ((Keyboard.Modifiers & (ModifierKeys.Shift | ModifierKeys.Control)) != 0)
                return;

            int count = ResultsList.Items.Count;
            if (count == 0) return;

            int cur = ResultsList.SelectedIndex;

            if (e.Key == Key.Up && cur == 0)
            {
                SearchBox.Focus();
                SearchBox.CaretIndex = SearchBox.Text.Length;
                e.Handled = true;
                return;
            }

            int next;
            if (cur < 0)
            {
                next = (e.Key == Key.Down) ? 0 : count - 1;
            }
            else
            {
                next = (e.Key == Key.Down) ? cur + 1 : cur - 1;
                if (next < 0) next = 0;
                if (next >= count) next = count - 1;
            }

            if (next != cur)
            {
                ResultsList.SelectedIndex = next;
                var item = ResultsList.SelectedItem;
                if (item != null)
                {
                    ResultsList.ScrollIntoView(item);
                    if (ResultsList.ItemContainerGenerator.ContainerFromIndex(next)
                        is System.Windows.Controls.ListViewItem lvi)
                    {
                        lvi.Focus();
                    }
                }
            }
            e.Handled = true;
            return;
        }
    }

    private int EffectiveSelectedCount =>
        IsSelectAllMode ? (_lastRows?.Count ?? 0) : _bigSel ? _bigCount : ResultsList.SelectedItems.Count;

    private void EnterSelectAllMode()
    {
        ExitBigSelection(refreshSummary: false);
        if (ResultsList.SelectedItems.Count > 0) ClearResultSelectionFast();
        IsSelectAllMode = true;
        UpdateSelectionSummary();
    }

    private void ExitSelectAllMode(bool refreshSummary = true)
    {
        if (!IsSelectAllMode) return;
        IsSelectAllMode = false;
        if (refreshSummary) UpdateSelectionSummary();
    }

    private void ExitBigSelection(bool refreshSummary = true)
    {
        if (!_bigSel) return;
        _bigSel = false;
        if (_lastRows is not null)
            foreach (var r in _lastRows) r.Picked = false;
        _bigCount = 0;
        _bigAnchor = null;
        _bigEnd = null;
        RefreshPickedContainers();
        if (refreshSummary) UpdateSelectionSummary();
    }

    private void RefreshPickedContainers()
    {
        if (_rowsPanel is null || !ResultsList.IsAncestorOf(_rowsPanel))
            _rowsPanel = FindVisualChild<VirtualizingStackPanel>(ResultsList);
        if (_rowsPanel is null) return;
        int n = System.Windows.Media.VisualTreeHelper.GetChildrenCount(_rowsPanel);
        for (int i = 0; i < n; i++)
        {
            if (System.Windows.Media.VisualTreeHelper.GetChild(_rowsPanel, i) is not ListViewItem c) continue;
            if (_bigSel && c.DataContext is SearchResultRow { Picked: true })
            {
                if (!ReferenceEquals(c.Tag, PickedTag))
                {
                    c.Tag = PickedTag;
                    _pickedTagsEver = true;
                }
            }
            else if (c.Tag is not null)
            {
                c.ClearValue(FrameworkElement.TagProperty);
            }
        }
    }

    private void SelectRangeBig(int a, int t, bool keepOthers)
    {
        var rows = _lastRows;
        if (rows is null || a < 0 || t < 0 || a >= rows.Count || t >= rows.Count) return;
        int lo = Math.Min(a, t), hi = Math.Max(a, t);
        var anchor = rows[a];

        if (!keepOthers && hi - lo + 1 <= SelectAllThreshold)
        {
            ExitBigSelection(refreshSummary: false);
            var pick = new List<object>(hi - lo + 1);
            for (int i = lo; i <= hi; i++) pick.Add(rows[i]);
            _restoringSelection = true;
            try
            {
                ResultsList.SelectedItems.Clear();
                RestoreResultSelection(pick);
            }
            finally
            {
                _restoringSelection = false;
            }
            SetWpfAnchor(anchor, a);
            UpdateSelectionSummary();
            return;
        }

        List<SearchResultRow>? keep = null;
        if (!_bigSel)
        {
            if (keepOthers && ResultsList.SelectedItems.Count > 0) keep = GetSelectedRows();
            if (ResultsList.SelectedItems.Count > 0) ClearResultSelectionFast();
        }
        else if (!keepOthers)
        {
            foreach (var r in rows) r.Picked = false;
        }

        if (keep is not null)
            foreach (var r in keep) r.Picked = true;
        for (int i = lo; i <= hi; i++) rows[i].Picked = true;

        _bigSel = true;
        _bigAnchor = anchor;
        _bigEnd = rows[t];
        _bigEndIndex = t;
        if (keepOthers)
        {
            int c = 0;
            foreach (var r in rows)
                if (r.Picked) c++;
            _bigCount = c;
        }
        else
        {
            _bigCount = hi - lo + 1;
        }

        RefreshPickedContainers();
        UpdateSelectionSummary();
    }

    private void ToggleBigRow(SearchResultRow row)
    {
        row.Picked = !row.Picked;
        _bigCount += row.Picked ? 1 : -1;
        _bigAnchor = row;
        _bigEnd = row;
        _bigEndIndex = -1;
        if (_bigCount <= 0)
        {
            ExitBigSelection();
            return;
        }
        RefreshPickedContainers();
        UpdateSelectionSummary();
    }

    private int FocusedRowIndex()
    {
        if (Keyboard.FocusedElement is DependencyObject d
            && ItemsControl.ContainerFromElement(ResultsList, d) is ListViewItem c)
            return ResultsList.ItemContainerGenerator.IndexFromContainer(c);
        return -1;
    }

    private int RangeAnchorIndex(int fallback)
    {
        var rows = _lastRows;
        if (rows is null) return fallback;
        object? anchor;
        if (_bigSel)
        {
            anchor = _bigAnchor;
        }
        else
        {
            object? info = LbAnchor?.GetValue(ResultsList);
            anchor = info as SearchResultRow
                ?? info?.GetType().GetProperty("Item", NpInst)?.GetValue(info);
            if (anchor is null && ResultsList.SelectedItems.Count == 1) anchor = ResultsList.SelectedItem;
        }
        if (anchor is not SearchResultRow ar) return fallback;
        int i = rows.IndexOf(ar);
        return i >= 0 ? i : fallback;
    }

    private int NavTargetIndex(Key key, int f, int count)
    {
        int first = 0, visible = 1;
        if (GetResultsScrollViewer() is { } sv)
        {
            first = (int)sv.VerticalOffset;
            visible = Math.Max(1, (int)sv.ViewportHeight);
        }
        int lastVisible = Math.Min(count - 1, first + visible - 1);
        return key switch
        {
            Key.End => count - 1,
            Key.Home => 0,
            Key.Up => Math.Max(0, f - 1),
            Key.Down => Math.Min(count - 1, f + 1),
            Key.PageDown => f < lastVisible ? lastVisible : Math.Min(count - 1, f + visible - 1),
            Key.PageUp => f > first ? first : Math.Max(0, f - visible + 1),
            _ => f
        };
    }

    private void FocusRowKeepSelection(int index)
    {
        if (index < 0 || index >= ResultsList.Items.Count) return;
        ResultsList.ScrollIntoView(ResultsList.Items[index]);
        ResultsList.UpdateLayout();
        if (TryFocusRowKeepSelection(index)) return;
        Dispatcher.BeginInvoke(new Action(() => TryFocusRowKeepSelection(index)),
            System.Windows.Threading.DispatcherPriority.Loaded);
    }

    private bool TryFocusRowKeepSelection(int index)
    {
        if (index >= ResultsList.Items.Count
            || ResultsList.ItemContainerGenerator.ContainerFromIndex(index) is not ListViewItem item)
            return false;
        if (Keyboard.FocusedElement is DependencyObject now
            && (ReferenceEquals(now, ResultsList) || ResultsList.IsAncestorOf(now)))
        {
            FocusManager.SetFocusedElement(this, null);
            if (!ReferenceEquals(Keyboard.Focus(this), this)) return false;
        }
        bool big = _bigSel;
        _focusingKeepBig = big;
        bool ok;
        try { ok = item.Focus(); }
        finally { _focusingKeepBig = false; }
        if (big && ResultsList.SelectedItems.Count > 0)
        {
            _restoringSelection = true;
            try { ResultsList.SelectedItems.Clear(); }
            finally { _restoringSelection = false; }
        }
        return ok;
    }

    private int BigEndIndex()
    {
        if (_bigEnd is null || _lastRows is not { } rows) return -1;
        if ((uint)_bigEndIndex < (uint)rows.Count && ReferenceEquals(rows[_bigEndIndex], _bigEnd)) return _bigEndIndex;
        return _bigEndIndex = rows.IndexOf(_bigEnd);
    }

    private static Dictionary<HdrTracer.Core.FileIndex, bool[]> BuildPickedMarks(List<SearchResultRow> rows)
    {
        var max = new Dictionary<HdrTracer.Core.FileIndex, int>();
        foreach (var r in rows)
        {
            if (!r.Picked) continue;
            if (!max.TryGetValue(r.SourceIndex, out int m) || r.EntryIndex > m) max[r.SourceIndex] = r.EntryIndex;
        }
        var marks = new Dictionary<HdrTracer.Core.FileIndex, bool[]>(max.Count);
        foreach (var (ix, m) in max) marks[ix] = new bool[m + 1];
        HdrTracer.Core.FileIndex? cur = null;
        bool[]? arr = null;
        foreach (var r in rows)
        {
            if (!r.Picked || r.EntryIndex < 0) continue;
            if (!ReferenceEquals(r.SourceIndex, cur))
            {
                cur = r.SourceIndex;
                arr = marks[cur];
            }
            arr![r.EntryIndex] = true;
        }
        return marks;
    }

    private bool HandleBigSelectionKey(KeyEventArgs e)
    {
        if (_lastRows is not { Count: > 0 } rows) return false;
        var mods = Keyboard.Modifiers;
        bool shift = (mods & ModifierKeys.Shift) != 0;
        bool ctrl = (mods & ModifierKeys.Control) != 0;
        bool nav = e.Key is Key.End or Key.Home or Key.Up or Key.Down or Key.PageUp or Key.PageDown;
        int f = _pendingFocusRow >= 0 ? _pendingFocusRow : FocusedRowIndex();
        if (!(nav && shift)) _pendingFocusRow = -1;
        int end = _bigSel ? BigEndIndex() : -1;

        if (nav && shift)
        {
            if (end >= 0) f = end;
            if (f < 0) f = ResultsList.SelectedIndex;
            if (f < 0) return false;
            int t = NavTargetIndex(e.Key, f, rows.Count);
            int a = RangeAnchorIndex(f);
            if (!_bigSel && !IsSelectAllMode && Math.Abs(t - a) + 1 <= SelectAllThreshold) return false;
            ExitSelectAllMode(refreshSummary: false);
            SelectRangeBig(a, t, keepOthers: false);
            _pendingFocusRow = t;
            Dispatcher.BeginInvoke(new Action(() =>
            {
                if (_pendingFocusRow != t) return;
                _pendingFocusRow = -1;
                FocusRowKeepSelection(t);
            }), System.Windows.Threading.DispatcherPriority.Input);
            return true;
        }

        if (!_bigSel) return false;

        if (e.Key == Key.Space && f >= 0)
        {
            if (shift) SelectRangeBig(RangeAnchorIndex(f), f, keepOthers: ctrl);
            else if (ctrl) ToggleBigRow(rows[f]);
            else
            {
                ExitBigSelection(refreshSummary: false);
                ResultsList.SelectedIndex = f;
            }
            return true;
        }

        if (nav && !ctrl)
        {
            if (f < 0) f = end;
            ExitBigSelection(refreshSummary: false);
            if (f >= 0) ResultsList.SelectedIndex = f;
        }
        return false;
    }

    private bool HandleBigSelectionClick(MouseButtonEventArgs e)
    {
        var mods = Keyboard.Modifiers & (ModifierKeys.Control | ModifierKeys.Shift);
        if (mods == 0 || _lastRows is not { Count: > 0 }) return false;
        if (e.OriginalSource is not DependencyObject src
            || ItemsControl.ContainerFromElement(ResultsList, src) is not ListViewItem { DataContext: SearchResultRow hit } item)
            return false;
        int t = ResultsList.ItemContainerGenerator.IndexFromContainer(item);
        if (t < 0) return false;

        if ((mods & ModifierKeys.Shift) != 0)
        {
            int a = RangeAnchorIndex(t);
            if (!_bigSel && !IsSelectAllMode && Math.Abs(t - a) + 1 <= SelectAllThreshold) return false;
            ExitSelectAllMode(refreshSummary: false);
            SelectRangeBig(a, t, keepOthers: (mods & ModifierKeys.Control) != 0);
        }
        else
        {
            if (!_bigSel) return false;
            ToggleBigRow(hit);
        }

        FocusRowKeepSelection(t);
        _dragArmed = false;
        _bulkClearOnUp = false;
        e.Handled = true;
        return true;
    }

    private void ResultsList_PreviewMouseRightButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (!_bigSel) return;
        if (e.OriginalSource is not DependencyObject src
            || ItemsControl.ContainerFromElement(ResultsList, src) is not ListViewItem { DataContext: SearchResultRow hit } item)
            return;
        if (hit.Picked)
        {
            item.Focus();
            e.Handled = true;
        }
        else
        {
            ExitBigSelection();
        }
    }

    private SearchResultRow? GetSelectedRow()
    {
        if (IsSelectAllMode && _lastRows is { Count: > 0 }) return _lastRows[0];
        if (_bigSel && _lastRows is not null)
        {
            if (Keyboard.FocusedElement is DependencyObject fd
                && ItemsControl.ContainerFromElement(ResultsList, fd) is ListViewItem { DataContext: SearchResultRow { Picked: true } fr })
                return fr;
            foreach (var r in _lastRows)
                if (r.Picked) return r;
            return null;
        }
        return ResultsList.SelectedItem as SearchResultRow;
    }

    private List<SearchResultRow> GetSelectedRows()
    {
        if (IsSelectAllMode && _lastRows is not null)
            return new List<SearchResultRow>(_lastRows);

        if (_bigSel && _lastRows is not null)
        {
            var picked = new List<SearchResultRow>(_bigCount);
            foreach (var r in _lastRows)
                if (r.Picked) picked.Add(r);
            return picked;
        }

        var rows = new List<SearchResultRow>(ResultsList.SelectedItems.Count);
        foreach (var item in ResultsList.SelectedItems)
        {
            if (item is SearchResultRow r) rows.Add(r);
        }
        return rows;
    }

    private void ResultsList_MouseDoubleClick(object sender, MouseButtonEventArgs e)
    {
        // 스크롤바 화살표를 연달아 누르면 더블클릭으로 인식되어 파일이 열린다.
        if (IsClickOnScrollBar(e)) return;

        // Shift·Ctrl을 누른 채로 하는 클릭은 선택 범위를 넓히려는 것이지 열려는 것이 아니다.
        // 같은 자리 근처를 짧은 간격으로 두 번 누르면 Windows가 더블클릭으로 세므로,
        // 선택을 조정하다 의도치 않게 파일이 열린다.
        if ((Keyboard.Modifiers & (ModifierKeys.Shift | ModifierKeys.Control)) != 0) return;

        OpenSelected();
    }

    private void MenuOpen_Click(object sender, RoutedEventArgs e)
    {
        var rows = GetSelectedRows();
        if (rows.Count == 0) return;

        if (rows.Count == 1)
        {
            OpenSelected();
            return;
        }

        int ok = 0, fail = 0;
        foreach (var row in rows)
        {
            try
            {
                Process.Start(new ProcessStartInfo
                {
                    FileName = row.Path,
                    UseShellExecute = true
                });
                ok++;
            }
            catch
            {
                fail++;
            }
        }

        if (ok > 0 && !string.IsNullOrWhiteSpace(SearchBox.Text))
            AddToHistory(SearchBox.Text);

        ShowFooterNotice(fail == 0
            ? string.Format(Loc.T("ctx.open.multi"), ok)
            : string.Format(Loc.T("ctx.open.partial"), ok, fail));
    }

    private static readonly HashSet<string> _executableExts = new(StringComparer.OrdinalIgnoreCase)
    {
        ".exe", ".msi", ".bat", ".cmd", ".com", ".ps1"
    };

    private static bool IsExecutablePath(string path)
    {
        if (string.IsNullOrWhiteSpace(path)) return false;
        if (System.IO.Directory.Exists(path)) return false;
        var ext = System.IO.Path.GetExtension(path);
        return !string.IsNullOrEmpty(ext) && _executableExts.Contains(ext);
    }

    private void ResultsContextMenu_Opened(object sender, RoutedEventArgs e)
    {
        _contextMenuOpen = true;
        var row = GetSelectedRow();
        CtxRunAsAdmin.IsEnabled = row is not null && IsExecutablePath(row.Path);
    }

    private void ResultsContextMenu_Closed(object sender, RoutedEventArgs e)
    {
        _contextMenuOpen = false;
        if (!string.IsNullOrEmpty(_lastSearchQuery))
            _indexChangedDebounce.Start();
    }

    private void MenuRunAsAdmin_Click(object sender, RoutedEventArgs e)
    {
        var row = GetSelectedRow();
        if (row is null) return;

        if (!IsExecutablePath(row.Path))
        {
            ShowFooterNotice($"{Loc.T("ctx.error")}: {Loc.T("ctx.notExecutable")}");
            return;
        }

        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = row.Path,
                UseShellExecute = true,
                Verb = "runas"
            };
            Process.Start(psi);
            ShowFooterNotice($"{Loc.T("ctx.runAsAdmin")}: {row.Name}");

            if (!string.IsNullOrWhiteSpace(SearchBox.Text))
                AddToHistory(SearchBox.Text);
        }
        catch (System.ComponentModel.Win32Exception wex) when (wex.NativeErrorCode == 1223)
        {
            
        }
        catch (Exception ex)
        {
            MessageBox.Show($"{Loc.T("ctx.error")}: {ex.Message}",
                Loc.T("ctx.error"), MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void MenuOpenWith_Click(object sender, RoutedEventArgs e)
    {
        var row = GetSelectedRow();
        if (row is null) return;

        if (!System.IO.File.Exists(row.Path))
        {
            ShowFooterNotice($"{Loc.T("ctx.error")}: {row.Path}");
            return;
        }

        try
        {
            var helper = new System.Windows.Interop.WindowInteropHelper(this);
            var info = new OPENASINFO
            {
                pcszFile  = row.Path,
                pcszClass = null,
                oaifInFlags = OAIF.OAIF_EXEC | OAIF.OAIF_ALLOW_REGISTRATION
            };
            int hr = SHOpenWithDialog(helper.Handle, ref info);
            if (hr != 0)
            {
                ShowFooterNotice($"{Loc.T("ctx.error")}: HRESULT=0x{hr:X8}");
            }
            else
            {
                if (!string.IsNullOrWhiteSpace(SearchBox.Text))
                    AddToHistory(SearchBox.Text);
            }
        }
        catch (Exception ex)
        {
            MessageBox.Show($"{Loc.T("ctx.error")}: {ex.Message}",
                Loc.T("ctx.error"), MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    [Flags]
    private enum OAIF : uint
    {
        OAIF_ALLOW_REGISTRATION = 0x00000001,
        OAIF_REGISTER_EXT       = 0x00000002,
        OAIF_EXEC               = 0x00000004,
        OAIF_FORCE_REGISTRATION = 0x00000008,
        OAIF_HIDE_REGISTRATION  = 0x00000020,
        OAIF_URL_PROTOCOL       = 0x00000040,
        OAIF_FILE_IS_URI        = 0x00000080
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct OPENASINFO
    {
        [MarshalAs(UnmanagedType.LPWStr)] public string pcszFile;
        [MarshalAs(UnmanagedType.LPWStr)] public string? pcszClass;
        public OAIF oaifInFlags;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, PreserveSig = false)]
    private static extern int SHOpenWithDialog(IntPtr hwndParent, ref OPENASINFO oainfo);

    private void OpenSelected()
    {
        var row = GetSelectedRow();
        if (row is null) return;

        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = row.Path,
                UseShellExecute = true 
            };
            Process.Start(psi);

            if (!string.IsNullOrWhiteSpace(SearchBox.Text))
                AddToHistory(SearchBox.Text);
        }
        catch (Exception ex)
        {
            ShowFooterNotice(string.Format(Loc.T("err.open"), ex.Message));
        }
    }

    private void MenuRevealInExplorer_Click(object sender, RoutedEventArgs e)
    {
        var row = GetSelectedRow();
        if (row is null) return;

        try
        {
            RevealInExplorer(row.Path);
        }
        catch (Exception ex)
        {
            ShowFooterNotice(string.Format(Loc.T("err.reveal"), ex.Message));
        }
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern int SHOpenFolderAndSelectItems(
        IntPtr pidlFolder,
        uint cidl,
        [In, MarshalAs(UnmanagedType.LPArray)] IntPtr[]? apidl,
        uint dwFlags);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr ILCreateFromPath([MarshalAs(UnmanagedType.LPWStr)] string pszPath);

    [DllImport("shell32.dll")]
    private static extern void ILFree(IntPtr pidl);

    [DllImport("ole32.dll")]
    private static extern int CoInitializeEx(IntPtr pvReserved, uint dwCoInit);

    [DllImport("ole32.dll")]
    private static extern void CoUninitialize();

    private static void RevealInExplorer(string path)
    {
        bool isDirectory = Directory.Exists(path);
        if (isDirectory && string.IsNullOrEmpty(Path.GetDirectoryName(path)))
        {
            OpenInExplorer(path);
            return;
        }

        try
        {
            Process.Start(new ProcessStartInfo
            {
                FileName = "explorer.exe",
                Arguments = $"/select,\"{path}\"",
                UseShellExecute = false
            });
        }
        catch
        {
            var dir = isDirectory ? path : Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(dir) && Directory.Exists(dir))
                OpenInExplorer(dir);
        }
    }

    private static void OpenInExplorer(string folderPath)
    {
        try
        {
            Process.Start(new ProcessStartInfo
            {
                FileName = folderPath,
                UseShellExecute = true
            });
        }
        catch { }
    }

    private void MenuSearchInFolder_Click(object sender, RoutedEventArgs e)
    {
        var rows = GetSelectedRows();
        if (rows.Count == 0) return;
        var row = rows[0];

        string folder;
        try
        {
            folder = System.IO.Directory.Exists(row.Path)
                ? row.Path
                : (System.IO.Path.GetDirectoryName(row.Path) ?? row.Path);
        }
        catch { return; }

        folder = folder.TrimEnd('\\') + "\\";
        string filter = folder.Contains(' ') ? "\"" + folder + "\"" : folder;

        var kept = new List<string>();
        foreach (var t in SplitQueryTokens(SearchBox.Text))
            if (!t.Contains('\\') && !t.Contains('/')) kept.Add(t);
        kept.Add(filter);

        SearchBox.Text = string.Join(" ", kept);
        RunSearch();
    }

    private static List<string> SplitQueryTokens(string raw)
    {
        var tokens = new List<string>();
        var sb = new System.Text.StringBuilder();
        bool inQuote = false;
        foreach (char c in raw)
        {
            if (c == '"') { inQuote = !inQuote; continue; }
            if (c == ' ' && !inQuote)
            {
                if (sb.Length > 0) { tokens.Add(sb.ToString()); sb.Clear(); }
                continue;
            }
            sb.Append(c);
        }
        if (sb.Length > 0) tokens.Add(sb.ToString());
        return tokens;
    }

    private void ExportRowsToCsv(IReadOnlyList<SearchResultRow> rows)
    {
        if (rows.Count == 0) return;

        var dlg = new Microsoft.Win32.SaveFileDialog
        {
            Filter = "CSV (*.csv)|*.csv",
            FileName = "HdrTracer_" + DateTime.Now.ToString("yyyyMMdd_HHmmss") + ".csv",
            DefaultExt = ".csv"
        };
        if (dlg.ShowDialog(this) != true) return;

        static string Esc(string s)
            => s.Contains('"') || s.Contains(',') || s.Contains('\n')
               ? "\"" + s.Replace("\"", "\"\"") + "\""
               : s;

        try
        {
            var sb = new System.Text.StringBuilder(rows.Count * 96);
            sb.Append(Loc.T("col.name")).Append(',')
              .Append(Loc.T("col.path")).Append(',')
              .Append(Loc.T("col.size")).Append(',')
              .AppendLine(Loc.T("col.date"));

            foreach (var r in rows)
            {
                sb.Append(Esc(r.Name)).Append(',')
                  .Append(Esc(r.Path)).Append(',')
                  .Append(r.SizeBytes).Append(',')
                  .AppendLine(Esc(r.ModifiedText));
            }

            System.IO.File.WriteAllText(dlg.FileName, sb.ToString(), new System.Text.UTF8Encoding(true));
            ShowFooterNotice(string.Format(Loc.T("export.done"), rows.Count));
        }
        catch (Exception ex)
        {
            InfoDialog.Show(this, Loc.T("common.error"), ex.Message);
        }
    }

    private void ExportAllResults()
    {
        if (ResultsList.ItemsSource is List<SearchResultRow> rows && rows.Count > 0)
            ExportRowsToCsv(rows);
    }

    private void MenuExportSelected_Click(object sender, RoutedEventArgs e)
    {
        var rows = GetSelectedRows();
        if (rows.Count > 0) ExportRowsToCsv(rows);
    }

    private void MenuCopyPath_Click(object sender, RoutedEventArgs e)
    {
        var rows = GetSelectedRows();
        if (rows.Count == 0) return;
        try
        {
            string text = string.Join(Environment.NewLine, rows.Select(r => r.Path));
            Clipboard.SetText(text);
            ShowFooterNotice(rows.Count == 1
                ? string.Format(Loc.T("ctx.copyPath.one"), rows[0].Path)
                : string.Format(Loc.T("ctx.copyPath.multi"), rows.Count));
        }
        catch { }
    }

    private void MenuCopyName_Click(object sender, RoutedEventArgs e)
    {
        var rows = GetSelectedRows();
        if (rows.Count == 0) return;
        try
        {
            string text = string.Join(Environment.NewLine, rows.Select(r => r.Name));
            Clipboard.SetText(text);
            ShowFooterNotice(rows.Count == 1
                ? string.Format(Loc.T("ctx.copyName.one"), rows[0].Name)
                : string.Format(Loc.T("ctx.copyName.multi"), rows.Count));
        }
        catch { }
    }

    private void MenuProperties_Click(object sender, RoutedEventArgs e)
    {
        var row = GetSelectedRow();
        if (row is null) return;
        try
        {
            ShowFileProperties(row.Path);
        }
        catch (Exception ex)
        {
            ShowFooterNotice(string.Format(Loc.T("err.props"), ex.Message));
        }
    }

    private readonly Dictionary<(HdrTracer.Core.FileIndex, int), (string Path, long Ticks)> _pendingRenames = new();

    private void ApplyPendingRenames(List<SearchResultRow> rows)
    {
        foreach (var r in rows)
        {
            var key = (r.SourceIndex, r.EntryIndex);
            if (!_pendingRenames.TryGetValue(key, out var p)) continue;
            if (string.Equals(r.SourceIndex.GetName(r.EntryIndex), System.IO.Path.GetFileName(p.Path), StringComparison.Ordinal))
                _pendingRenames.Remove(key);
            else
                r.ApplyRename(p.Path);
        }

        long now = Environment.TickCount64;
        foreach (var key in _pendingRenames.Where(kv => now - kv.Value.Ticks > 5000).Select(kv => kv.Key).ToList())
            _pendingRenames.Remove(key);
    }

    private void MenuRename_Click(object sender, RoutedEventArgs e)
    {
        var row = GetSelectedRow();
        if (row is null) return;

        try
        {
            if (!RobustDelete.PathExists(row.Path))
            {
                ShowFooterNotice($"{Loc.T("ctx.error")}: {row.Path}");
                return;
            }

            string oldName = System.IO.Path.GetFileName(row.Path);
            string? dir = System.IO.Path.GetDirectoryName(row.Path);
            if (dir is null) return;

            bool isDir = System.IO.Directory.Exists(row.Path);
            string? newName = PromptForText(
                Loc.T("ctx.rename.title"),
                Loc.T("ctx.rename.prompt"),
                oldName,
                selectExtension: isDir);
            if (string.IsNullOrWhiteSpace(newName) || newName == oldName) return;

            if (!isDir)
            {
                string oldExt = System.IO.Path.GetExtension(oldName);
                string newExt = System.IO.Path.GetExtension(newName);
                if (!string.Equals(oldExt, newExt, StringComparison.OrdinalIgnoreCase))
                {
                    if (!ConfirmDialog.Show(this, Loc.T("ctx.rename.title"), Loc.T("ctx.rename.extWarn")))
                        return;
                }
            }

            string newPath = System.IO.Path.Combine(dir, newName);

            if (isDir)
                System.IO.Directory.Move(row.Path, newPath);
            else
                System.IO.File.Move(row.Path, newPath);

            row.ApplyRename(newPath);
            _pendingRenames[(row.SourceIndex, row.EntryIndex)] = (newPath, Environment.TickCount64);
            ShowFooterNotice($"{oldName} → {newName}");
        }
        catch (Exception ex)
        {
            MessageBox.Show($"{Loc.T("ctx.error")}: {ex.Message}",
                Loc.T("ctx.error"), MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void MenuCopyFile_Click(object sender, RoutedEventArgs e)
    {
        var rows = GetSelectedRows();
        if (rows.Count == 0) return;

        try
        {
            var paths = new System.Collections.Specialized.StringCollection();
            int skipped = 0;
            foreach (var row in rows)
            {
                if (RobustDelete.PathExists(row.Path))
                    paths.Add(row.Path);
                else
                    skipped++;
            }

            if (paths.Count == 0)
            {
                ShowFooterNotice($"{Loc.T("ctx.error")}: {Loc.T("ctx.copyFile.none")}");
                return;
            }

            Clipboard.SetFileDropList(paths);

            ShowFooterNotice(paths.Count == 1
                ? $"{Loc.T("ctx.copyFile")}: {rows[0].Name}"
                : string.Format(Loc.T("ctx.copyFile.multi"), paths.Count));
        }
        catch (Exception ex)
        {
            ShowFooterNotice($"{Loc.T("ctx.error")}: {ex.Message}");
        }
    }

    private void MenuDelete_Click(object sender, RoutedEventArgs e)
    {
        var rows = GetSelectedRows();
        if (rows.Count == 0) return;

        static string Shorten(string s, int max = 60)
            => s.Length <= max ? s : s[..(max / 2 - 1)] + "…" + s[^(max / 2 - 1)..];

        var dangerous = rows.Select(r => r.Path)
                            .Where(IsDangerousPath)
                            .Distinct(StringComparer.OrdinalIgnoreCase)
                            .ToList();

        string confirmMsg;
        if (rows.Count == 1)
        {
            confirmMsg = $"{Loc.T("ctx.delete.confirm")}\n\n{Shorten(rows[0].Path, 90)}";
        }
        else
        {
            const int previewMax = 10;
            var names = rows.Take(previewMax)
                            .Select(r =>
                            {
                                string n = System.IO.Path.GetFileName(r.Path.TrimEnd('\\'));
                                if (string.IsNullOrEmpty(n)) n = r.Path;
                                n = Shorten(n);
                                return IsDangerousPath(r.Path) ? "⚠ " + n : n;
                            })
                            .ToList();
            string list = string.Join("\n", names);
            if (rows.Count > previewMax)
                list += "\n" + string.Format(Loc.T("ctx.delete.more"), rows.Count - previewMax);

            confirmMsg = string.Format(Loc.T("ctx.delete.confirm.multi"), rows.Count)
                         + "\n\n" + list;
        }

        if (dangerous.Count > 0)
            confirmMsg = Loc.T("ctx.delete.danger") + "\n\n" + confirmMsg;

        if (!ConfirmDialog.Show(this, Loc.T("ctx.delete.title"), confirmMsg))
            return;

        var report = RobustDelete.Run(this, rows.Select(r => r.Path).ToList(), IsDangerousPath);

        ShowFooterNotice(DeleteNotice.Build(report, rows.Count == 1 ? rows[0].Name : null));

        if (report.FailCount > 0)
            RobustDelete.ShowFailureReport(this, report);

        if (ResultsList.ItemsSource is List<SearchResultRow> shown && report.DeletedPaths.Count > 0)
        {
            long now = Environment.TickCount64;
            var gone = new HashSet<(HdrTracer.Core.FileIndex, int)>();
            foreach (var r in rows)
            {
                if (!report.DeletedPaths.Contains(r.Path)) continue;
                var key = (r.SourceIndex, r.EntryIndex);
                gone.Add(key);
                _recentlyDeletedEntries[key] = now;
            }

            var remaining = shown.Where(r => !gone.Contains((r.SourceIndex, r.EntryIndex))).ToList();
            SetResultRows(remaining);
        }
    }

    private static bool IsDangerousPath(string path)
    {
        if (string.IsNullOrWhiteSpace(path)) return false;

        string p = path.TrimEnd('\\', '/');

        if (p.Length <= 2 && p.Length >= 1 && p.EndsWith(":")) return true;
        if (p.Length == 2 && char.IsLetter(p[0]) && p[1] == ':') return true;

        string win  = Environment.GetFolderPath(Environment.SpecialFolder.Windows).TrimEnd('\\');
        string pf   = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles).TrimEnd('\\');
        string pf86 = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86).TrimEnd('\\');
        string progData = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData).TrimEnd('\\');
        string users = Path.Combine(Path.GetPathRoot(win) ?? "C:\\", "Users").TrimEnd('\\');
        string userHome = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile).TrimEnd('\\');

        if (StartsWithDir(p, win) || StartsWithDir(p, pf) || StartsWithDir(p, pf86)
            || StartsWithDir(p, progData)) return true;

        if (p.Equals(users, StringComparison.OrdinalIgnoreCase)) return true;
        if (p.Equals(userHome, StringComparison.OrdinalIgnoreCase)) return true;

        return false;

        static bool StartsWithDir(string p, string baseDir)
        {
            if (string.IsNullOrEmpty(baseDir)) return false;
            if (p.Equals(baseDir, StringComparison.OrdinalIgnoreCase)) return true;
            return p.StartsWith(baseDir + "\\", StringComparison.OrdinalIgnoreCase);
        }
    }

    private static string? PromptForText(string title, string prompt, string defaultValue, bool selectExtension = true)
    {
        return InputDialog.Show(
            System.Windows.Application.Current?.MainWindow,
            title, prompt, defaultValue, selectAll: selectExtension);
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct SHELLEXECUTEINFO
    {
        public int cbSize;
        public uint fMask;
        public IntPtr hwnd;
        public string lpVerb;
        public string lpFile;
        public string lpParameters;
        public string lpDirectory;
        public int nShow;
        public IntPtr hInstApp;
        public IntPtr lpIDList;
        public string lpClass;
        public IntPtr hkeyClass;
        public uint dwHotKey;
        public IntPtr hIcon;
        public IntPtr hProcess;
    }

    private const uint SEE_MASK_INVOKEIDLIST = 0x0000000C;

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool ShellExecuteEx(ref SHELLEXECUTEINFO lpExecInfo);

    private static void ShowFileProperties(string path)
    {
        var info = new SHELLEXECUTEINFO();
        info.cbSize = Marshal.SizeOf(info);
        info.lpVerb = "properties";
        info.lpFile = path;
        info.nShow = 1;       
        info.fMask = SEE_MASK_INVOKEIDLIST;
        ShellExecuteEx(ref info);
    }

    private void MainWindow_Closed(object? sender, EventArgs e)
    {
        _searchCts?.Cancel();
        foreach (var p in _preloaders) p.Stop();
        _globalHotkey?.Dispose();
        _trayIcon?.Dispose();

        foreach (var slot in _multi.Slots)
        {
            if (slot.Index is null) continue;
            if (!_cacheMeta.TryGetValue(slot.DriveLetter, out var meta)) continue;

            if (meta.JournalId == 0) continue;

            try
            {
                var driveInfo = new System.IO.DriveInfo(slot.DriveLetter + "\\");
                if (driveInfo.DriveType == System.IO.DriveType.Removable) continue;
            }
            catch { continue; }

            try
            {
                long lastUsn = slot.Monitor?.CurrentUsn ?? 0;
                IndexStore.Save(new IndexStore.CacheData
                {
                    DriveLetter = slot.DriveLetter,
                    VolumeSerial = meta.VolumeSerial,
                    JournalId = meta.JournalId,
                    LastUsn = lastUsn,
                    Index = slot.Index
                });
            }
            catch (Exception ex)
            {
                Debug.WriteLine($"[{slot.DriveLetter}] Save failed: {ex.Message}");
            }
        }

        _watcher.Dispose();
        _multi.DisposeAll();
    }

    private void MainWindow_Closing(object? sender, System.ComponentModel.CancelEventArgs e)
    {
        if (_settings.MinimizeToTrayOnClose && !_reallyClose && _trayIcon is not null)
        {
            e.Cancel = true;
            _trayIcon.HideWindow();
            return;
        }

        try
        {
            var b = WindowState == WindowState.Normal
                ? new Rect(Left, Top, ActualWidth, ActualHeight)
                : RestoreBounds;
            if (b.Width >= 100 && b.Height >= 100)
            {
                _settings.WinLeft = b.Left;
                _settings.WinTop = b.Top;
                _settings.WinWidth = b.Width;
                _settings.WinHeight = b.Height;
                _settings.WinMaximized = WindowState == WindowState.Maximized;
                _settings.LastSearchQuery = SearchBox.Text;
                _settings.Save();
            }
        }
        catch { }
    }

    private void TitleBarButton_PreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (ReferenceEquals(sender, MinimizeButton))
            _cueAfterRestore = KnCurrent?.GetValue(null) is { } kn && KnAdorner?.GetValue(kn) is not null
                ? Keyboard.FocusedElement : null;
        if (sender is not Button b || !b.Focusable || b.IsKeyboardFocused) return;
        b.Focusable = false;
        Dispatcher.BeginInvoke(new Action(() => b.Focusable = true), System.Windows.Threading.DispatcherPriority.Input);
    }

    private const System.Reflection.BindingFlags KnStatic = System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Static;
    private static readonly System.Reflection.PropertyInfo? KnCurrent = typeof(KeyboardNavigation).GetProperty("Current", KnStatic);
    private static readonly System.Reflection.PropertyInfo? KnAlways = typeof(KeyboardNavigation).GetProperty("AlwaysShowFocusVisual", KnStatic);
    private static readonly System.Reflection.MethodInfo? KnShow = typeof(KeyboardNavigation).GetMethod("ShowFocusVisual", KnStatic, Type.EmptyTypes);
    private static readonly System.Reflection.FieldInfo? KnAdorner = typeof(KeyboardNavigation).GetField("_focusVisualAdornerCache",
        System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance);

    private IInputElement? _cueAfterRestore;

    private (HdrTracer.Core.FileIndex Src, int Entry)? _focusRowKey;

    private void FocusTrackedRow(bool allowScroll)
    {
        if (!IsActive || _lastRows is not { Count: > 0 } rows) return;

        var focused = Keyboard.FocusedElement;
        bool onWindow = focused is null || ReferenceEquals(focused, this);
        if (_focusRowKey is not { } key)
        {
            if (onWindow) ResultsList.Focus();
            return;
        }
        if (focused is not null && !ReferenceEquals(focused, this) && !ReferenceEquals(focused, ResultsList))
        {
            if (focused is not DependencyObject fd
                || ItemsControl.ContainerFromElement(ResultsList, fd) is not ListViewItem { DataContext: SearchResultRow cr })
                return;
            if (ReferenceEquals(cr.SourceIndex, key.Src) && cr.EntryIndex == key.Entry) return;
        }

        int index = -1;
        for (int i = 0; i < rows.Count; i++)
            if (ReferenceEquals(rows[i].SourceIndex, key.Src) && rows[i].EntryIndex == key.Entry) { index = i; break; }
        if (index < 0 || !(_bigSel ? rows[index].Picked : ResultsList.SelectedItems.Contains(rows[index])))
        {
            if (onWindow) ResultsList.Focus();
            return;
        }

        var item = ResultsList.ItemContainerGenerator.ContainerFromIndex(index) as ListViewItem;
        if (item is null && allowScroll)
        {
            ResultsList.ScrollIntoView(rows[index]);
            ResultsList.UpdateLayout();
            item = ResultsList.ItemContainerGenerator.ContainerFromIndex(index) as ListViewItem;
        }
        if (item is null) return;

        if (_cueAfterRestore is not null) _cueAfterRestore = item;

        if (Keyboard.FocusedElement is DependencyObject now
            && (ReferenceEquals(now, ResultsList) || ResultsList.IsAncestorOf(now)))
        {
            FocusManager.SetFocusedElement(this, null);
            if (!ReferenceEquals(Keyboard.Focus(this), this)) return;
        }

        item.Focus();
    }

    private void RestoreFocusCueAfterMinimize()
    {
        if (_cueAfterRestore is { } target) ScheduleFocusCue(target);
    }

    private void ScheduleFocusCue(IInputElement target)
    {
        if (KnAlways is null || KnShow is null) return;

        Dispatcher.BeginInvoke(new Action(() =>
        {
            if (!ReferenceEquals(_cueAfterRestore, target) || !ReferenceEquals(Keyboard.FocusedElement, target)) return;
            if (!IsActive) return;
            _cueAfterRestore = null;
            ShowFocusCueNow();
            if (IsFocusCueShown()) _cueElement = target;
        }), System.Windows.Threading.DispatcherPriority.Input);
    }

    private IInputElement? _cueElement;

    private static bool IsFocusCueShown()
        => KnCurrent?.GetValue(null) is { } kn && KnAdorner?.GetValue(kn) is not null;

    private static void ShowFocusCueNow()
    {
        if (KnAlways is null || KnShow is null || IsFocusCueShown()) return;

        object? prev = KnAlways.GetValue(null);
        try
        {
            KnAlways.SetValue(null, true);
            KnShow.Invoke(null, null);
        }
        catch { }
        finally
        {
            if (prev is not null) KnAlways.SetValue(null, prev);
        }
    }

    private WindowState _lastShownState = WindowState.Normal;

    private void MainWindow_StateChanged(object? sender, EventArgs e)
    {
        MaximizeButton.Content = WindowState == WindowState.Maximized ? "\uE923" : "\uE922";
        MaximizeButton.ToolTip = Loc.T(WindowState == WindowState.Maximized ? "tip.restore" : "tip.maximize");

        if (WindowState == WindowState.Minimized) return;
        bool sameAsBefore = WindowState == _lastShownState;
        _lastShownState = WindowState;
        if (sameAsBefore) return;

        Dispatcher.BeginInvoke(new Action(() =>
        {
            RefreshResultListLayout();
        }), System.Windows.Threading.DispatcherPriority.Render);
    }

    private void RefreshResultListLayout()
    {
        var src = ResultsList.ItemsSource;
        if (src is null) return;

        double offset = 0;
        var sv = FindVisualChild<System.Windows.Controls.ScrollViewer>(ResultsList);
        if (sv is not null) offset = sv.VerticalOffset; 

        var selected = ResultsList.SelectedItems.Count > 0
            ? new List<object>(ResultsList.SelectedItems.Cast<object>()) : null;

        object? anchorInfo = LbAnchor?.GetValue(ResultsList);
        object? anchor = anchorInfo?.GetType()
            .GetProperty("Item", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance)
            ?.GetValue(anchorInfo);

        object? focusedRow = Keyboard.FocusedElement is DependencyObject fd
            && ItemsControl.ContainerFromElement(ResultsList, fd) is ListViewItem fItem ? fItem.DataContext : null;
        bool hadCue = focusedRow is not null && IsFocusCueShown();

        _restoringSelection = true;
        try
        {
            ResultsList.ItemsSource = null;
            ResultsList.ItemsSource = src;

            if (selected is not null)
            {
                try { RestoreResultSelection(selected); }
                catch { }
            }
        }
        finally
        {
            _restoringSelection = false;
        }

        ResultsList.UpdateLayout();

        if (sv is not null) sv.ScrollToVerticalOffset(offset);

        if (focusedRow is null && anchor is null) return;
        ResultsList.UpdateLayout();

        if (focusedRow is not null
            && ResultsList.ItemContainerGenerator.ContainerFromItem(focusedRow) is ListViewItem item)
        {
            bool canFocus = true;
            if (Keyboard.FocusedElement is DependencyObject now
                && (ReferenceEquals(now, ResultsList) || ResultsList.IsAncestorOf(now)))
            {
                FocusManager.SetFocusedElement(this, null);
                canFocus = ReferenceEquals(Keyboard.Focus(this), this);
            }
            if (canFocus)
            {
                item.Focus();
                if (hadCue) ShowFocusCueNow();
            }
        }

        if (anchor is not null) SetWpfAnchor(anchor, -1);
    }

    private void SetWpfAnchor(object row, int index)
    {
        try
        {
            if (IcNewInfo is null) return;
            var items = ResultsList.Items;
            if (index < 0 || index >= items.Count || !ReferenceEquals(items[index], row)) index = items.IndexOf(row);
            if (index < 0) return;
            object? info = IcNewInfo.Invoke(ResultsList, new object?[] { row, ResultsList.ItemContainerGenerator.ContainerFromIndex(index), index });
            if (info is null) return;
            if (LbAnchorInternal is not null) LbAnchorInternal.SetValue(ResultsList, info);
            else if (LbAnchorField is not null) LbAnchorField.SetValue(ResultsList, info);
            else LbAnchor?.SetValue(ResultsList, info);
        }
        catch { }
    }

    private static readonly System.Reflection.PropertyInfo? LbAnchorInternal = typeof(System.Windows.Controls.ListBox)
        .GetProperty("AnchorItemInternal", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance);
    private static readonly System.Reflection.FieldInfo? LbAnchorField = typeof(System.Windows.Controls.ListBox)
        .GetField("_anchorItem", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance);

    private const System.Reflection.BindingFlags NpInst = System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance;
    private static readonly System.Reflection.PropertyInfo? SelChangeProp = typeof(System.Windows.Controls.Primitives.Selector).GetProperty("SelectionChange", NpInst);
    private static readonly Type? SelChangerType = typeof(System.Windows.Controls.Primitives.Selector).GetNestedType("SelectionChanger", System.Reflection.BindingFlags.NonPublic);
    private static readonly System.Reflection.MethodInfo? ScBegin = SelChangerType?.GetMethod("Begin", NpInst, Type.EmptyTypes);
    private static readonly System.Reflection.MethodInfo? ScEnd = SelChangerType?.GetMethod("End", NpInst, Type.EmptyTypes);
    private static readonly System.Reflection.MethodInfo? ScSelect = SelChangerType?.GetMethod("Select", NpInst);
    private static readonly System.Reflection.MethodInfo? IcNewInfo = typeof(ItemsControl).GetMethod("NewItemInfo", NpInst);

    private void RestoreResultSelection(List<object> selected)
    {
        object? sc = SelChangeProp?.GetValue(ResultsList);
        if (sc is null || ScBegin is null || ScEnd is null || ScSelect is null || IcNewInfo is null)
        {
            foreach (var r in selected) ResultsList.SelectedItems.Add(r);
            return;
        }

        var indexOf = new Dictionary<object, int>(selected.Count, ReferenceEqualityComparer.Instance);
        foreach (var r in selected) indexOf[r] = -1;

        int index = 0, left = indexOf.Count;
        foreach (var item in ResultsList.Items)
        {
            if (indexOf.ContainsKey(item))
            {
                indexOf[item] = index;
                if (--left == 0) break;
            }
            index++;
        }

        ScBegin.Invoke(sc, null);
        try
        {
            foreach (var r in selected)
            {
                int i = indexOf[r];
                if (i < 0) continue;
                var info = IcNewInfo.Invoke(ResultsList, new object?[] { r, null, i });
                ScSelect.Invoke(sc, new object?[] { info, true });
            }
        }
        finally
        {
            ScEnd.Invoke(sc, null);
        }
    }

    private static readonly System.Reflection.PropertyInfo? LbAnchor = typeof(System.Windows.Controls.ListBox)
        .GetProperty("AnchorItem", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance);

    private static T? FindVisualChild<T>(System.Windows.DependencyObject parent) where T : System.Windows.DependencyObject
    {
        int count = System.Windows.Media.VisualTreeHelper.GetChildrenCount(parent);
        for (int i = 0; i < count; i++)
        {
            var child = System.Windows.Media.VisualTreeHelper.GetChild(parent, i);
            if (child is T typed) return typed;
            var deeper = FindVisualChild<T>(child);
            if (deeper is not null) return deeper;
        }
        return null;
    }

    private void MenuDropdownButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button btn) return;

        var menu = new ContextMenu
        {
            PlacementTarget = btn,
            Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom
        };

        var settingsItem = new MenuItem
        {
            Header = Loc.T("menu.settings"),
            InputGestureText = "Ctrl+,"
        };
        settingsItem.Click += (_, _) => SettingsButton_Click(sender, e);
        menu.Items.Add(settingsItem);

        menu.Items.Add(new Separator());

        var rebuildItem = new MenuItem
        {
            Header = Loc.T("menu.refresh"),
            InputGestureText = "F5"
        };
        rebuildItem.Click += async (_, _) => await RebuildIndex();
        menu.Items.Add(rebuildItem);

        var resetColsItem = new MenuItem { Header = Loc.T("menu.resetCols") };
        resetColsItem.Click += (_, _) => ResetColumnWidths();
        menu.Items.Add(resetColsItem);

        menu.Items.Add(new Separator());

        var zoomItem = new MenuItem { Header = Loc.T("menu.zoom") };

        var zoomInItem = new MenuItem { Header = Loc.T("menu.zoom.in"), InputGestureText = "Ctrl++" };
        zoomInItem.Click += (_, _) => ZoomIn();
        zoomItem.Items.Add(zoomInItem);

        var zoomOutItem = new MenuItem { Header = Loc.T("menu.zoom.out"), InputGestureText = "Ctrl+-" };
        zoomOutItem.Click += (_, _) => ZoomOut();
        zoomItem.Items.Add(zoomOutItem);

        zoomItem.Items.Add(new Separator());

        var zoomResetItem = new MenuItem { Header = Loc.T("menu.zoom.reset"), InputGestureText = "Ctrl+0" };
        zoomResetItem.Click += (_, _) => ZoomReset();
        zoomItem.Items.Add(zoomResetItem);

        menu.Items.Add(zoomItem);

        menu.Items.Add(new Separator());

        var filterItem = new MenuItem { Header = Loc.T("menu.filter") };

        void AddFilter(string key, string locKey)
        {
            var mi = new MenuItem { Header = Loc.T(locKey) };
            mi.Click += (_, _) => ApplyFilter(key);
            filterItem.Items.Add(mi);
        }

        AddFilter("doc",   "filter.doc");
        AddFilter("img",   "filter.img");
        AddFilter("media", "filter.media");
        AddFilter("exe",   "filter.exe");
        AddFilter("zip",   "filter.zip");

        filterItem.Items.Add(new Separator());

        var sizeItem = new MenuItem { Header = Loc.T("filter.size") };
        void AddSize(string locKey, string? token)
        {
            var mi = new MenuItem { Header = Loc.T(locKey) };
            mi.Click += (_, _) => ApplyAttrFilter(isSize: true, token);
            sizeItem.Items.Add(mi);
        }
        AddSize("filter.size.10mb",  ">10MB");
        AddSize("filter.size.100mb", ">100MB");
        AddSize("filter.size.1gb",   ">1GB");
        sizeItem.Items.Add(new Separator());
        AddSize("filter.clear", null);
        filterItem.Items.Add(sizeItem);

        var dateItem = new MenuItem { Header = Loc.T("filter.date") };
        void AddDate(string locKey, string? token)
        {
            var mi = new MenuItem { Header = Loc.T(locKey) };
            mi.Click += (_, _) => ApplyAttrFilter(isSize: false, token);
            dateItem.Items.Add(mi);
        }
        AddDate("filter.date.today", ">today");
        AddDate("filter.date.week",  ">week");
        AddDate("filter.date.month", ">month");
        AddDate("filter.date.year",  ">year");
        dateItem.Items.Add(new Separator());
        AddDate("filter.clear", null);
        filterItem.Items.Add(dateItem);

        var kindItem = new MenuItem { Header = Loc.T("filter.kind") };
        void AddKind(string locKey, string? token)
        {
            var mi = new MenuItem { Header = Loc.T(locKey) };
            mi.Click += (_, _) => ApplyKindFilter(token);
            kindItem.Items.Add(mi);
        }
        AddKind("filter.kind.folder", "folder:");
        AddKind("filter.kind.file",   "file:");
        kindItem.Items.Add(new Separator());
        AddKind("filter.clear", null);
        filterItem.Items.Add(kindItem);

        menu.Items.Add(filterItem);

        menu.Items.Add(new Separator());

        var shortcutItem = new MenuItem { Header = Loc.T("menu.shortcuts") };
        shortcutItem.Click += (_, _) => ShowShortcuts();
        menu.Items.Add(shortcutItem);

        menu.Items.Add(new Separator());

        var langItem = new MenuItem { Header = Loc.T("menu.language") };

        foreach (var lang in Loc.SupportedLanguages)
        {
            var target = lang;

            var row = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
            row.Children.Add(new TextBlock
            {
                Text = Loc.Current == target ? "\u2713" : "",   
                Width = 18,
                FontSize = 12,
                VerticalAlignment = VerticalAlignment.Center
            });
            row.Children.Add(new TextBlock
            {
                Text = Loc.T(Loc.NameKey(target)),
                VerticalAlignment = VerticalAlignment.Center
            });

            var item = new MenuItem { Header = row };
            item.Click += (_, _) => ChangeLanguage(target);
            langItem.Items.Add(item);
        }

        menu.Items.Add(langItem);

        menu.Items.Add(new Separator());

        var searchHelpItem = new MenuItem { Header = Loc.T("menu.searchHelp") };
        searchHelpItem.Click += (_, _) => InfoDialog.Show(this, Loc.T("help.search.title"), Loc.T("help.search.body"));
        menu.Items.Add(searchHelpItem);

        var exportItem = new MenuItem
        {
            Header = Loc.T("menu.export"),
            IsEnabled = ResultsList.ItemsSource is List<SearchResultRow> { Count: > 0 }
        };
        exportItem.Click += (_, _) => ExportAllResults();
        menu.Items.Add(exportItem);

        var aboutItem = new MenuItem { Header = Loc.T("menu.about") };
        aboutItem.Click += (_, _) => ShowAbout();
        menu.Items.Add(aboutItem);

        menu.Items.Add(new Separator());

        var exitItem = new MenuItem { Header = Loc.T("tray.exit") };
        exitItem.Click += (_, _) =>
        {
            _reallyClose = true;
            Close();
        };
        menu.Items.Add(exitItem);

        menu.IsOpen = true;
    }

    private void ChangeLanguage(Loc.Lang lang)
    {
        if (Loc.Current == lang) return;

        Loc.Current = lang;
        _settings.Language = Loc.ToCode(lang);
        _settings.Save();

        _footerNoticeTimer.Stop();
        _footerNoticeUntil = DateTime.MinValue;
        _footerBeforeSelection = null;

        ApplyLocalizedTexts();

        if (EffectiveSelectedCount > 0) UpdateSelectionSummary();
    }

    private void ApplyLocalizedTexts()
    {
        HdrDrive.Content = Loc.T("col.drive");
        HdrName.Content  = Loc.T("col.name");
        HdrPath.Content  = Loc.T("col.path");
        HdrSize.Content  = Loc.T("col.size");
        HdrDate.Content  = Loc.T("col.date");

        MenuDropdownButton.ToolTip = Loc.T("tip.menu");
        MinimizeButton.ToolTip     = Loc.T("tip.minimize");
        MaximizeButton.ToolTip     = Loc.T(WindowState == WindowState.Maximized ? "tip.restore" : "tip.maximize");
        CloseButton.ToolTip        = Loc.T("tip.close");
        SearchButton.ToolTip       = Loc.T("tip.search");
        ClearSearchButton.ToolTip  = Loc.T("tip.clearSearch");
        
        Resources["TipDelete"]     = Loc.T("tip.delete");
        Resources["TipPin"]        = Loc.T("tip.pin");

        CtxOpen.Header       = Loc.T("ctx.open");
        CtxRunAsAdmin.Header = Loc.T("ctx.runAsAdmin");
        CtxOpenWith.Header   = Loc.T("ctx.openWith");
        CtxReveal.Header     = Loc.T("ctx.reveal");
        CtxSearchFolder.Header = Loc.T("ctx.searchFolder");
        CtxExport.Header     = Loc.T("ctx.export");
        CtxCopyPath.Header   = Loc.T("ctx.copyPath");
        CtxCopyName.Header   = Loc.T("ctx.copyName");
        CtxRename.Header     = Loc.T("ctx.rename");
        CtxCopyFile.Header   = Loc.T("ctx.copyFile");
        CtxDelete.Header     = Loc.T("ctx.delete");
        CtxProperties.Header = Loc.T("ctx.properties");
        
        SearchPlaceholder.Text = Loc.T("search.placeholder");
        EmptyHintTitle.Text = Loc.T("empty.title");
        EmptyHintBody.Text  = Loc.T("empty.body");

        UpdateFooterSummary();
    }

    private async Task RebuildIndex()
    {
        if (!ConfirmDialog.Show(this, Loc.T("refresh.confirm.title"), Loc.T("refresh.confirm.msg")))
            return;

        try
        {
            _searchCts?.Cancel();
            SearchBox.Clear();
            SetResultRows(null);
            SearchBox.IsEnabled = false;
            StatusBanner.Visibility = Visibility.Visible;
            StatusText.Text = Loc.T("status.indexing");

            await Task.Yield();

            await Task.Run(() =>
            {
                foreach (var p in _preloaders) p.Stop();

                _multi.DisposeAll();

                var cacheDir = System.IO.Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                    "HdrTracer", "indexes");
                if (System.IO.Directory.Exists(cacheDir))
                {
                    try
                    {
                        foreach (var f in System.IO.Directory.GetFiles(cacheDir, "*.dat"))
                            System.IO.File.Delete(f);
                    }
                    catch { }
                }
            });

            _preloaders.Clear();
            _cacheMeta.Clear();

            var drives = DriveDetector.GetIndexableDrives(_settings.IndexRemovableDrives);
            foreach (var letter in drives)
            {
                _multi.AddSlot(new MultiDriveIndex.DriveSlot { DriveLetter = letter });
            }
            UpdateFooterSummary();

            var sw = Stopwatch.StartNew();
            StartIndexingProgress();   
            var tasks = _multi.Slots.Select(slot => Task.Run(() => BuildOneDrive(slot))).ToArray();
            await Task.WhenAll(tasks);
            StopIndexingProgress();
            sw.Stop();

            foreach (var slot in _multi.Slots)
            {
                StartMonitorIfReady(slot);
                StartMetadataPreloader(slot);
            }

            _ignoreIndexChangesUntil = DateTime.UtcNow.AddSeconds(2);

            StatusBanner.Visibility = Visibility.Collapsed;
            SearchBox.IsEnabled = true;
            SearchBox.Focus();
            UpdateFooterSummary();

            ShowFooterNotice($"{Loc.T("status.refreshDone")} ({sw.ElapsedMilliseconds}ms)");
        }
        catch (Exception ex)
        {
            StatusBanner.Visibility = Visibility.Collapsed;
            SearchBox.IsEnabled = true;
            MessageBox.Show($"{Loc.T("refresh.fail")}: {ex.Message}", Loc.T("common.error"),
                MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void ShowShortcuts()
    {
        var dlg = new ShortcutsWindow { Owner = this };
        dlg.ShowDialog();
    }

    private void ShowAbout()
    {
        var dlg = new AboutWindow() { Owner = this };
        dlg.ShowDialog();
    }

    private async void SettingsButton_Click(object sender, RoutedEventArgs e)
    {
        var dlg = new SettingsWindow(_settings) { Owner = this };
        var result = dlg.ShowDialog();
        if (result == true && dlg.ModeSwitchStarted)
        {
            _reallyClose = true;
            Close();
            return;
        }
        if (result == true)
        {
            if (dlg.HotkeyChanged || (_settings.GlobalHotkeyEnabled && _globalHotkey?.IsRegistered != true))
            {
                if (_settings.GlobalHotkeyEnabled) RegisterGlobalHotkey();
                else UnregisterGlobalHotkey();
            }

            if (dlg.HiddenSystemChanged || dlg.ExcludedChanged)
            {
                _engine.HideHiddenSystemItems = !_settings.ShowHiddenSystemItems;
                _engine.ExcludedFolderNames = _settings.ExcludedFolders.ToArray();
                if (!string.IsNullOrEmpty(_lastSearchQuery))
                    RunSearch(queryOverride: _lastSearchQuery);
            }

            if (dlg.RemovableChanged)
            {
                await ApplyRemovableSettingChange();
            }
        }
    }

    private async Task ApplyRemovableSettingChange()
    {
        if (_settings.IndexRemovableDrives)
        {
            var indexable = DriveDetector.GetIndexableDrives(includeRemovable: true);
            foreach (var letter in indexable)
            {
                if (_multi.ContainsDrive(letter)) continue;
                if (!DriveDetector.IsRemovable(letter)) continue;

                var slot = new MultiDriveIndex.DriveSlot { DriveLetter = letter };
                _multi.AddSlot(slot);
                UpdateFooterSummary();

                await Task.Run(() => BuildOneDrive(slot));
                StartMonitorIfReady(slot);
                StartMetadataPreloader(slot);
                UpdateFooterSummary();
            }

            if (!string.IsNullOrEmpty(_lastSearchQuery))
                RunSearch(queryOverride: _lastSearchQuery);
        }
        else
        {
            var slots = _multi.Slots;
            foreach (var slot in slots)
            {
                if (DriveDetector.IsRemovable(slot.DriveLetter))
                {
                    _watcher.UnregisterVolume(slot.DriveLetter);
                    for (int i = _preloaders.Count - 1; i >= 0; i--)
                    {
                        if (string.Equals(_preloaders[i].DriveLetter, slot.DriveLetter, StringComparison.OrdinalIgnoreCase))
                        {
                            _preloaders[i].Stop();
                            _preloaders.RemoveAt(i);
                        }
                    }
                    _multi.RemoveDrive(slot.DriveLetter);
                }
            }
            UpdateFooterSummary();

            if (!string.IsNullOrEmpty(_lastSearchQuery))
                RunSearch(queryOverride: _lastSearchQuery);
        }
    }

    private void ZoomIn()
    {
        ApplyZoom(Math.Min(ZoomMax, ContentScale.ScaleX + ZoomStep));
    }

    private void ZoomOut()
    {
        ApplyZoom(Math.Max(ZoomMin, ContentScale.ScaleX - ZoomStep));
    }

    private void ZoomReset()
    {
        ApplyZoom(1.0);
    }

    private void ApplyZoom(double scale)
    {
        scale = Math.Round(Math.Clamp(scale, ZoomMin, ZoomMax), 2);
        ContentScale.ScaleX = scale;
        ContentScale.ScaleY = scale;
        _settings.UiZoom = scale;
        _settings.Save();
    }

    private void Window_PreviewMouseWheel(object sender, System.Windows.Input.MouseWheelEventArgs e)
    {
        if ((Keyboard.Modifiers & ModifierKeys.Control) == ModifierKeys.Control)
        {
            if (e.Delta > 0) ZoomIn();
            else if (e.Delta < 0) ZoomOut();
            e.Handled = true;
        }
    }

    private void MinimizeButton_Click(object sender, RoutedEventArgs e) => WindowState = WindowState.Minimized;

    private void MaximizeButton_Click(object sender, RoutedEventArgs e)
        => WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;

    private void CloseButton_Click(object sender, RoutedEventArgs e) => Close();
}

public sealed class SearchResultRow : System.ComponentModel.INotifyPropertyChanged
{
    public event System.ComponentModel.PropertyChangedEventHandler? PropertyChanged;

    public required HdrTracer.Core.FileIndex SourceIndex { get; init; }
    public required int EntryIndex { get; init; }
    public required string Drive { get; init; }
    public required string Kind { get; init; }
    public bool Picked { get; set; }

    private string? _name;
    private string? _path;
    private string _sizeText = "";
    private string _modifiedText = "";
    private long _sizeBytes;
    private DateTime _modifiedUtc;
    private bool _pathResolved;
    private volatile bool _metaResolved;
    private long _sortKeySeen;

    private System.Windows.Media.ImageSource? _icon;
    private bool _iconResolved;

    public string Name { get { ResolveName(); return _name!; } }
    public string Path { get { ResolvePath(); return _path!; } }
    public string SizeText { get { ResolveMeta(); return _sizeText; } }
    public string ModifiedText { get { ResolveMeta(); return _modifiedText; } }
    public long SizeBytes { get { ResolveMeta(); return _sizeBytes; } }
    public DateTime ModifiedUtc { get { ResolveMeta(); return _modifiedUtc; } }

    public long SortSize
    {
        get
        {
            long v;
            if (Kind == "폴더") v = -1;
            else if (_metaResolved) v = _sizeBytes;
            else if (SourceIndex.HasMetadata(EntryIndex)) v = SourceIndex.GetSize(EntryIndex);
            else { ResolveMeta(); v = _sizeBytes; }
            _sortKeySeen = v;
            return v;
        }
    }

    public DateTime SortModified
    {
        get
        {
            DateTime v;
            if (_metaResolved) v = _modifiedUtc;
            else if (SourceIndex.HasMetadata(EntryIndex)) v = SourceIndex.GetModifiedUtc(EntryIndex);
            else { ResolveMeta(); v = _modifiedUtc; }
            _sortKeySeen = v.Ticks;
            return v;
        }
    }

    public bool SortKeyChanged(bool bySize)
    {
        if (!SourceIndex.HasMetadata(EntryIndex)) return false;
        if (bySize)
            return Kind != "폴더" && SourceIndex.GetSize(EntryIndex) != _sortKeySeen;
        return SourceIndex.GetModifiedUtc(EntryIndex).Ticks != _sortKeySeen;
    }

    public System.Windows.Media.ImageSource? Icon
    {
        get
        {
            if (!_iconResolved)
            {
                _iconResolved = true;
                ResolvePath(); 
                _icon = IconCache.GetIcon(_path!, Kind == "폴더");
            }
            return _icon;
        }
    }

    private bool _nameResolved;
    private void ResolveName()
    {
        if (_nameResolved) return;
        _nameResolved = true;
        _name = _pathResolved ? System.IO.Path.GetFileName(_path) : SourceIndex.GetName(EntryIndex);
    }

    public void ApplyRename(string newPath)
    {
        _path = newPath;
        _pathResolved = true;
        _name = System.IO.Path.GetFileName(newPath);
        _nameResolved = true;
        _iconResolved = false;
        _icon = null;
        PropertyChanged?.Invoke(this, new System.ComponentModel.PropertyChangedEventArgs(nameof(Name)));
        PropertyChanged?.Invoke(this, new System.ComponentModel.PropertyChangedEventArgs(nameof(Path)));
        PropertyChanged?.Invoke(this, new System.ComponentModel.PropertyChangedEventArgs(nameof(Icon)));
    }

    public bool RefreshMetaIfChanged()
    {
        if (!_metaResolved || !SourceIndex.HasMetadata(EntryIndex)) return false;
        long size = Kind == "폴더" ? _sizeBytes : SourceIndex.GetSize(EntryIndex);
        DateTime modified = SourceIndex.GetModifiedUtc(EntryIndex);
        if (size == _sizeBytes && modified == _modifiedUtc) return false;
        lock (this) { _metaResolved = false; }
        PropertyChanged?.Invoke(this, new System.ComponentModel.PropertyChangedEventArgs(nameof(SizeText)));
        PropertyChanged?.Invoke(this, new System.ComponentModel.PropertyChangedEventArgs(nameof(ModifiedText)));
        PropertyChanged?.Invoke(this, new System.ComponentModel.PropertyChangedEventArgs(nameof(SizeBytes)));
        PropertyChanged?.Invoke(this, new System.ComponentModel.PropertyChangedEventArgs(nameof(ModifiedUtc)));
        return true;
    }

    private void ResolvePath()
    {
        if (_pathResolved) return;
        _pathResolved = true;
        _path = SourceIndex.GetFullPath(EntryIndex) ?? "";
        _name = System.IO.Path.GetFileName(_path);
        _nameResolved = true;
    }

    private void ResolveMeta()
    {
        if (_metaResolved) return;
        lock (this)
        {
            if (_metaResolved) return;
            ResolveMetaCore();
            _metaResolved = true;
        }
    }

    private void ResolveMetaCore()
    {
        if (SourceIndex.HasMetadata(EntryIndex))
        {
            _sizeBytes = SourceIndex.GetSize(EntryIndex);
            _modifiedUtc = SourceIndex.GetModifiedUtc(EntryIndex);

            if (Kind != "폴더")
                _sizeText = HdrTracer.Core.FileInfoFetcher.FormatSize(_sizeBytes);
            _modifiedText = HdrTracer.Core.FileInfoFetcher.FormatDate(_modifiedUtc);
            return;
        }

        ResolvePath();
        var info = HdrTracer.Core.FileInfoFetcher.Get(_path!);
        if (info.Found)
        {
            _sizeBytes = info.Size;
            _modifiedUtc = info.ModifiedUtc;
            if (Kind != "폴더")
                _sizeText = HdrTracer.Core.FileInfoFetcher.FormatSize(info.Size);
            _modifiedText = HdrTracer.Core.FileInfoFetcher.FormatDate(info.ModifiedUtc);
        }
    }
}

public sealed class HistoryItem
{
    public string Query { get; init; } = "";
    public bool IsPinned { get; init; }
    public string Display  => (IsPinned ? "\uD83D\uDCCC " : "") + Query;   
    public string PinGlyph => IsPinned ? "\uE77A" : "\uE718";              
}
