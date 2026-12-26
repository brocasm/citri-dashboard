# frozen_string_literal: true

require 'test_helper'
require 'citri/router/catalog'

# W1-T1: MODELS extraction from a .ru, read-only regex (P5-D1), no eval.
class RouterCatalogTest < Minitest::Test
  def fixture(text)
    path = File.join(Dir.mktmpdir, 'config_x.ru')
    File.write(path, text)
    path
  end

  def test_ignores_commented_models_line_and_reads_the_real_one
    path = fixture(<<~RU)
      # MODELS = ['commented']
      MODELS = ['Qwen4 35B A3B GSQ-RCO', 'qwen4-35b'] # 2 alias
    RU
    assert_equal ['Qwen4 35B A3B GSQ-RCO', 'qwen4-35b'], Citri::Router::Catalog.models_in(path)
  end

  def test_comma_inside_a_quoted_name_is_kept
    path = fixture("MODELS = ['a,b']\n")
    assert_equal ['a,b'], Citri::Router::Catalog.models_in(path)
  end

  def test_empty_array_returns_empty
    path = fixture("MODELS = []\n")
    assert_equal [], Citri::Router::Catalog.models_in(path)
  end

  def test_absent_models_returns_nil
    path = fixture("engine = Citri::Launcher.load_engine('X').new\n")
    assert_nil Citri::Router::Catalog.models_in(path)
  end

  def test_leading_space_or_tab_is_parsed
    path = fixture("  MODELS = ['x']\n\tMODELS = ['y']\n")
    assert_equal ['x'], Citri::Router::Catalog.models_in(path)
  end

  def test_duplicate_names_are_uniqed
    path = fixture("MODELS = ['a', 'a', 'b']\n")
    assert_equal ['a', 'b'], Citri::Router::Catalog.models_in(path)
  end

  def test_models_spanning_two_lines_returns_nil
    path = fixture("MODELS = ['a',\n          'b']\n")
    assert_nil Citri::Router::Catalog.models_in(path)
  end

  # cfg-dir hotfix: discover reads config_*.ru from the dir root (the config
  # dir ~/.config/citri-server), NOT from an examples/ subdir.
  def test_discover_maps_backends_with_models_and_skips_dashboard
    root = Dir.mktmpdir
    File.write(File.join(root, 'config_qwen4.ru'), "MODELS = ['q1', 'q2']\n")
    File.write(File.join(root, 'config_muse.ru'), "MODELS = ['m1']\n")
    File.write(File.join(root, 'config_dashboard.ru'), "run -> lambda {}\n")
    catalog = nil
    quiet { catalog = Citri::Router::Catalog.discover(root) }
    assert_equal({ 'qwen4' => { ru: File.join(root, 'config_qwen4.ru'), models: ['q1', 'q2'], engine: nil },
                   'muse' => { ru: File.join(root, 'config_muse.ru'), models: ['m1'], engine: nil } },
                 catalog)
  end

  def test_discover_includes_engine_from_load_engine_line
    root = Dir.mktmpdir
    File.write(File.join(root, 'config_qwen4.ru'),
               "MODELS = ['q1']\nengine = Citri::Launcher.load_engine('Qwen4/RX7900XTX').new(\n")
    File.write(File.join(root, 'config_muse.ru'), "MODELS = ['m1']\nengine = Citri::Launcher.load_engine(\"MuseGlimmer15/RX7900XTX\").new(\n")
    catalog = nil
    quiet { catalog = Citri::Router::Catalog.discover(root) }
    assert_equal 'Qwen4/RX7900XTX', catalog['qwen4'][:engine]
    assert_equal 'MuseGlimmer15/RX7900XTX', catalog['muse'][:engine]
  end

  def test_engine_in_reads_single_and_double_quoted
    assert_equal 'Qwen4/RX7900XTX',
                 Citri::Router::Catalog.engine_in(fixture("engine = Citri::Launcher.load_engine('Qwen4/RX7900XTX').new(\n"))
    assert_equal 'MuseGlimmer15/RX7900XTX',
                 Citri::Router::Catalog.engine_in(fixture('engine = Citri::Launcher.load_engine("MuseGlimmer15/RX7900XTX").new('))
  end

  def test_engine_in_nil_when_absent_commented_empty_or_multiline
    assert_nil Citri::Router::Catalog.engine_in(fixture("MODELS = ['x']\n"))
    assert_nil Citri::Router::Catalog.engine_in(fixture("# engine = Citri::Launcher.load_engine('X').new\n"))
    assert_nil Citri::Router::Catalog.engine_in(fixture("engine = Citri::Launcher.load_engine('').new\n"))
    assert_nil Citri::Router::Catalog.engine_in(fixture("engine = Citri::Launcher.load_engine(\n  'X').new\n"))
  end

  def test_discover_raises_naming_both_files_on_duplicate_alias
    root = Dir.mktmpdir
    File.write(File.join(root, 'config_a.ru'), "MODELS = ['dup']\n")
    File.write(File.join(root, 'config_b.ru'), "MODELS = ['dup']\n")
    err = assert_raises(Citri::Router::Catalog::Error) do
      quiet { Citri::Router::Catalog.discover(root) }
    end
    assert_match(/config_a\.ru/, err.message)
    assert_match(/config_b\.ru/, err.message)
  end

  # P5 hotfix 3 regression: examples/config_*.ru carry UTF-8; reading under
  # a clean env (US-ASCII default_external) must not raise.
  def test_models_in_reads_utf8_ru_under_ascii_default_external
    path = fixture("# — generated\nMODELS = ['x']\n")
    original = Encoding.default_external
    begin
      Encoding.default_external = Encoding::US_ASCII
      assert_equal ['x'], Citri::Router::Catalog.models_in(path)
    ensure
      Encoding.default_external = original
    end
  end
end
