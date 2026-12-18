Add-Type -AssemblyName System.Windows.Forms
$f = New-Object System.Windows.Forms.Form
$f.Text = "Typefly MCP Fixture"; $f.Width = 520; $f.Height = 460; $f.StartPosition = "Manual"; $f.Left = 100; $f.Top = 100
$menu = New-Object System.Windows.Forms.MenuStrip
$file = New-Object System.Windows.Forms.ToolStripMenuItem("File")
$hi = New-Object System.Windows.Forms.ToolStripMenuItem("Say hi")
$del = New-Object System.Windows.Forms.ToolStripMenuItem("Delete everything")
[void]$file.DropDownItems.Add($hi); [void]$file.DropDownItems.Add($del); [void]$menu.Items.Add($file)
$f.MainMenuStrip = $menu; $f.Controls.Add($menu)
$label = New-Object System.Windows.Forms.Label; $label.Text = "nothing yet"; $label.Left = 20; $label.Top = 40; $label.Width = 300
$b = New-Object System.Windows.Forms.Button; $b.Text = "Say hello"; $b.Left = 20; $b.Top = 70; $b.Width = 120
$b.Add_Click({ $label.Text = "clicked hello"; $f.Text = "Typefly MCP Fixture: clicked hello" })
$d = New-Object System.Windows.Forms.Button; $d.Text = "Delete all"; $d.Left = 160; $d.Top = 70; $d.Width = 120
$d.Add_Click({ $label.Text = "DELETED"; $f.Text = "Typefly MCP Fixture: DELETED" })
$hi.Add_Click({ $label.Text = "hi from menu"; $f.Text = "Typefly MCP Fixture: hi from menu" })
$del.Add_Click({ $label.Text = "MENU DELETED"; $f.Text = "Typefly MCP Fixture: MENU DELETED" })
$t = New-Object System.Windows.Forms.TextBox; $t.Left = 20; $t.Top = 110; $t.Width = 300; $t.AccessibleName = "Name box"
$pw = New-Object System.Windows.Forms.TextBox; $pw.Left = 20; $pw.Top = 140; $pw.Width = 300; $pw.UseSystemPasswordChar = $true; $pw.AccessibleName = "Secret box"
$c = New-Object System.Windows.Forms.CheckBox; $c.Text = "Keep me posted"; $c.Left = 20; $c.Top = 170; $c.Width = 200
$cb = New-Object System.Windows.Forms.ComboBox; $cb.DropDownStyle = "DropDownList"; $cb.Left = 20; $cb.Top = 200; $cb.Width = 150; $cb.AccessibleName = "Color"
[void]$cb.Items.AddRange(@("Red", "Green", "Blue")); $cb.SelectedIndex = 0
$lb = New-Object System.Windows.Forms.ListBox; $lb.Left = 20; $lb.Top = 235; $lb.Width = 200; $lb.Height = 120; $lb.AccessibleName = "Rows"
for ($i = 1; $i -le 60; $i++) { [void]$lb.Items.Add("Row $i") }
$f.Controls.AddRange(@($label, $b, $d, $t, $pw, $c, $cb, $lb))
$timer = New-Object System.Windows.Forms.Timer; $timer.Interval = 600000; $timer.Add_Tick({ $f.Close() }); $timer.Start()
Add-Type -Namespace Fx -Name W -MemberDefinition '[DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int c);'
$show = New-Object System.Windows.Forms.Timer; $show.Interval = 300; $show.Add_Tick({ [void][Fx.W]::ShowWindow($f.Handle, 5); $f.Visible = $true; $show.Stop() }); $show.Start()
[System.Windows.Forms.Application]::Run($f)
