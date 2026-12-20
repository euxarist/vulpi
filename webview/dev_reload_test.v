module webview

import os
import sync.stdatomic
import time

fn dev_reload_test_root(name string) string {
	root := os.join_path(os.vtmp_dir(), 'vulpi_dev_reload_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'js')) or { panic(err) }
	os.mkdir_all(os.join_path(root, 'tests')) or { panic(err) }
	os.write_file(os.join_path(root, 'index.html'), '<p>one</p>') or { panic(err) }
	os.write_file(os.join_path(root, 'js', 'app.js'), 'let a = 1') or { panic(err) }
	os.write_file(os.join_path(root, 'tests', 'app_test.js'), 'test') or { panic(err) }
	return root
}

fn dev_reload_test_body(mut reg ProtocolRegistry, path string) string {
	resp := reg.resolve_uri('vulpi://app/${path}') or { return 'error: ${err.msg()}' }
	if resp.file_path != '' {
		return os.read_file(resp.file_path) or { '' }
	}
	return resp.body.bytestr()
}

fn test_dev_reload_files_are_relative_sorted_and_skip_prefixes() {
	root := dev_reload_test_root('files')
	defer {
		os.rmdir_all(root) or {}
	}
	files := dev_reload_files(DevReloadOptions{
		root: root
		skip: ['tests/']
	})
	assert files == ['index.html', 'js/app.js']
}

fn test_dev_reload_is_refused_in_release_builds() {
	if !release_build() {
		return
	}
	root := dev_reload_test_root('release')
	defer {
		os.rmdir_all(root) or {}
	}
	opts := DevReloadOptions{
		root: root
	}
	mut reg := new_protocol_registry()
	mut serve_err := ''
	reg.serve_dir_from_disk(opts) or { serve_err = err.msg() }
	assert serve_err.contains('disabled in release builds')

	mut global_serve_err := ''
	dev_serve_dir(opts) or { global_serve_err = err.msg() }
	assert global_serve_err.contains('disabled in release builds')

	mut watch_err := ''
	reg.watch_dir_from_disk(opts, fn () {}) or { watch_err = err.msg() }
	assert watch_err.contains('disabled in release builds')

	mut global_watch_err := ''
	dev_watch_dir(opts, fn () {}) or { global_watch_err = err.msg() }
	assert global_watch_err.contains('disabled in release builds')
}

fn test_serve_dir_from_disk_serves_the_current_file_contents() {
	if release_build() {
		return
	}
	root := dev_reload_test_root('serve')
	defer {
		os.rmdir_all(root) or {}
	}
	mut reg := new_protocol_registry()
	served := reg.serve_dir_from_disk(DevReloadOptions{
		root: root
		skip: ['tests/']
	})!
	assert served == ['index.html', 'js/app.js']
	initial_body := dev_reload_test_body(mut reg, 'index.html')
	assert initial_body == '<p>one</p>'
	// The asset is read on every request, so an edit shows without
	// registering again.
	os.write_file(os.join_path(root, 'index.html'), '<p>two</p>')!
	updated_body := dev_reload_test_body(mut reg, 'index.html')
	assert updated_body == '<p>two</p>'
	skipped_body := dev_reload_test_body(mut reg, 'tests/app_test.js')
	assert skipped_body != 'test'
}

fn test_serve_dir_from_disk_refuses_a_missing_root() {
	if release_build() {
		return
	}
	mut reg := new_protocol_registry()
	reg.serve_dir_from_disk(DevReloadOptions{
		root: os.join_path(os.vtmp_dir(), 'vulpi_dev_reload_missing_${os.getpid()}')
	}) or {
		assert err.msg().contains('is not a directory')
		return
	}
	assert false, 'a missing root must be refused'
}

fn test_dev_reload_fingerprint_changes_on_a_same_size_edit() {
	root := dev_reload_test_root('fingerprint')
	defer {
		os.rmdir_all(root) or {}
	}
	opts := DevReloadOptions{
		root: root
	}
	before := dev_reload_fingerprint(opts)
	assert dev_reload_fingerprint(opts) == before
	os.write_file(os.join_path(root, 'js', 'app.js'), 'let a = 2')!
	assert dev_reload_fingerprint(opts) != before
}

fn test_watch_dir_from_disk_reports_changes_and_serves_new_files() {
	if release_build() {
		return
	}
	root := dev_reload_test_root('watch')
	defer {
		os.rmdir_all(root) or {}
	}
	opts := DevReloadOptions{
		root:     root
		interval: 10 * time.millisecond
	}
	mut reg := new_protocol_registry()
	reg.serve_dir_from_disk(opts)!
	changes := stdatomic.new_atomic(0)
	mut watcher := reg.watch_dir_from_disk(opts, fn [changes] () {
		changes.add(1)
	})!
	os.write_file(os.join_path(root, 'extra.css'), 'p {}')!
	deadline := time.now().add(2 * time.second)
	for changes.load() == 0 && time.now() < deadline {
		time.sleep(5 * time.millisecond)
	}
	watcher.stop()
	changed_count := changes.load()
	assert changed_count >= 1
	// The file added after start-up is registered before the callback runs.
	extra_body := dev_reload_test_body(mut reg, 'extra.css')
	assert extra_body == 'p {}'
	// Nothing is reported after stop.
	seen := changes.load()
	os.write_file(os.join_path(root, 'index.html'), '<p>late</p>')!
	time.sleep(50 * time.millisecond)
	final_count := changes.load()
	assert final_count == seen
}
